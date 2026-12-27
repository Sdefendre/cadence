//
//  PublicAudioLibrary.swift
//  Cadence
//
//  Searches Internet Archive only for files explicitly marked CC0 1.0. Download links are
//  never accepted from a prompt or an agent: a short-lived opaque token issued by search is
//  required, and metadata is checked a second time immediately before downloading.

import Foundation
import CadenceCore

actor PublicAudioLibrary {
  struct Result: Sendable, Equatable {
    let token: String
    let identifier: String
    let title: String
    let artist: String
    let license: String

    var agentValue: AgentValue {
      ["id": .string(token), "title": .string(title), "artist": .string(artist), "license": .string(license)]
    }
  }

  enum Error: LocalizedError, Equatable {
    case invalidQuery
    case noPublicAudio
    case invalidResponse
    case expiredSelection
    case unavailable
    case unlicensed
    case unsafeDownload
    case tooLarge

    var errorDescription: String? {
      switch self {
      case .invalidQuery: "Use a short search phrase without control characters."
      case .noPublicAudio: "No CC0 public-domain MP3s matched that search."
      case .invalidResponse: "The public-audio catalog returned an unexpected response."
      case .expiredSelection: "That public-audio result has expired. Search again and choose it again."
      case .unavailable: "That result no longer has an approved MP3 available."
      case .unlicensed: "Cadence could not verify a CC0 1.0 license for that audio."
      case .unsafeDownload: "Cadence blocked an unsafe public-audio download."
      case .tooLarge: "That public-audio file is larger than Cadence’s 50 MB limit."
      }
    }
  }

  typealias Fetcher = @Sendable (URL) async throws -> Data
  typealias Downloader = @Sendable (URL, URL) async throws -> Void

  static let shared = PublicAudioLibrary()
  private static let archiveHost = "archive.org"
  private static let cc0LicenseURLs: Set<String> = [
    "https://creativecommons.org/publicdomain/zero/1.0",
    "http://creativecommons.org/publicdomain/zero/1.0",
  ]
  private static let maxBytes = 50_000_000
  private static let tokenLifetime: Duration = .seconds(15 * 60)

  private struct Selection: Sendable {
    let identifier: String
    let title: String
    let artist: String
    let expires: ContinuousClock.Instant
  }

  private let fetcher: Fetcher
  private let downloader: Downloader
  private var selections: [String: Selection] = [:]

  init(fetch: Fetcher? = nil, download: Downloader? = nil) {
    fetcher = fetch ?? { url in try await PublicAudioLibrary.fetchJSON(url) }
    downloader = download ?? { source, destination in try await PublicAudioLibrary.streamDownload(source, to: destination) }
  }

  func search(_ query: String) async throws -> [Result] {
    purgeExpiredSelections()
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (2...120).contains(term.count), !term.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
      throw Error.invalidQuery
    }
    var components = URLComponents(string: "https://archive.org/advancedsearch.php")!
    let licenseFilter = #"(licenseurl:"https://creativecommons.org/publicdomain/zero/1.0/" OR licenseurl:"http://creativecommons.org/publicdomain/zero/1.0/")"#
    // Exclude items that have only text, video, or a non-MP3 audio format.
    // Item metadata still needs rechecking at download time for size and license.
    let mp3Filter = #"(format:"VBR MP3" OR format:"MP3" OR format:"128Kbps MP3" OR format:"64Kbps MP3" OR format:"320Kbps MP3")"#
    components.queryItems = [
      .init(name: "q", value: "mediatype:audio AND \(licenseFilter) AND \(mp3Filter) AND (\(term))"),
      .init(name: "fl[]", value: "identifier"), .init(name: "fl[]", value: "title"),
      .init(name: "fl[]", value: "creator"), .init(name: "fl[]", value: "licenseurl"),
      .init(name: "rows", value: "12"), .init(name: "output", value: "json"),
    ]
    guard let url = components.url, Self.isArchiveAPIURL(url) else { throw Error.unsafeDownload }
    let response = try await Self.object(fetcher, url)
    let docs = ((response["response"] as? [String: Any])?["docs"] as? [[String: Any]]) ?? []
    let now = ContinuousClock.now
    let results = docs.compactMap { document -> Result? in
      guard let identifier = Self.cleanIdentifier(Self.string(document["identifier"])),
            let license = Self.cc0License(Self.string(document["licenseurl"])) else { return nil }
      let title = Self.display(Self.string(document["title"]), fallback: identifier)
      let artist = Self.display(Self.string(document["creator"]), fallback: "Unknown artist")
      let token = UUID().uuidString.lowercased()
      selections[token] = Selection(identifier: identifier, title: title, artist: artist,
                                    expires: now.advanced(by: Self.tokenLifetime))
      return Result(token: token, identifier: identifier, title: title, artist: artist, license: license)
    }
    guard !results.isEmpty else { throw Error.noPublicAudio }
    return results
  }

  /// Resolves one opaque result token, rechecks its archive item and streams its approved MP3
  /// into a new temporary file. The caller must immediately hand it to Cadence's normal importer.
  func download(_ token: String) async throws -> (file: URL, title: String, artist: String) {
    purgeExpiredSelections()
    guard let selection = selections.removeValue(forKey: token) else { throw Error.expiredSelection }
    guard let itemURL = URL(string: "https://archive.org/metadata/\(selection.identifier)"), Self.isArchiveAPIURL(itemURL) else {
      throw Error.unsafeDownload
    }
    let metadata = try await Self.object(fetcher, itemURL)
    let itemMetadata = metadata["metadata"] as? [String: Any] ?? [:]
    guard Self.cc0License(Self.string(itemMetadata["licenseurl"])) != nil else { throw Error.unlicensed }
    guard let file = Self.approvedMP3(in: metadata["files"] as? [[String: Any]] ?? []) else { throw Error.unavailable }
    let name = file.name
    guard Self.safeFileName(name), let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
          let remote = URL(string: "https://archive.org/download/\(selection.identifier)/\(encodedName)"), Self.isArchiveAPIURL(remote) else {
      throw Error.unsafeDownload
    }
    let root = FileManager.default.temporaryDirectory.appending(path: "Cadence-Public-Audio", directoryHint: .isDirectory)
    let directory = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let destination = directory.appendingPathComponent(Self.safeDisplayName(selection.title)).appendingPathExtension("mp3")
    do {
      try await downloader(remote, destination)
      return (destination, selection.title, selection.artist)
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }

  private func purgeExpiredSelections() {
    let now = ContinuousClock.now
    selections = selections.filter { $0.value.expires > now }
  }

  private struct ArchiveFile {
    let name: String
    let size: Int
  }

  private static func approvedMP3(in files: [[String: Any]]) -> ArchiveFile? {
    for file in files {
      guard let name = string(file["name"]), name.lowercased().hasSuffix(".mp3"), safeFileName(name),
            let sizeText = string(file["size"]), let size = Int(sizeText), (1...maxBytes).contains(size) else { continue }
      let format = string(file["format"])?.lowercased() ?? ""
      guard format.contains("mp3") else { continue }
      return ArchiveFile(name: name, size: size)
    }
    return nil
  }

  private static func object(_ fetch: Fetcher, _ url: URL) async throws -> [String: Any] {
    let data = try await fetch(url)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Error.invalidResponse }
    return object
  }

  private static func fetchJSON(_ url: URL) async throws -> Data {
    guard isArchiveAPIURL(url) else { throw Error.unsafeDownload }
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.setValue("CadenceStudio/1.0 public-audio", forHTTPHeaderField: "User-Agent")
    let session = URLSession(configuration: .ephemeral, delegate: ArchiveRedirectPolicy(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
          isTrustedArchiveURL(http.url ?? url), data.count <= 2_000_000 else { throw Error.invalidResponse }
    return data
  }

  private static func streamDownload(_ url: URL, to destination: URL) async throws {
    guard isArchiveAPIURL(url) else { throw Error.unsafeDownload }
    var request = URLRequest(url: url, timeoutInterval: 45)
    request.setValue("CadenceStudio/1.0 public-audio", forHTTPHeaderField: "User-Agent")
    let session = URLSession(configuration: .ephemeral, delegate: ArchiveRedirectPolicy(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), isTrustedArchiveURL(http.url ?? url),
          let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased().split(separator: ";").first,
          ["audio/mpeg", "audio/mp3", "audio/x-mpeg"].contains(String(type)),
          (http.expectedContentLength == NSURLSessionTransferSizeUnknown ||
            (1...Int64(maxBytes)).contains(http.expectedContentLength)) else { throw Error.unsafeDownload }
    guard FileManager.default.createFile(atPath: destination.path, contents: nil,
                                         attributes: [.posixPermissions: 0o600]) else { throw Error.unsafeDownload }
    let handle = try FileHandle(forWritingTo: destination)
    defer { try? handle.close() }
    var byteCount = 0
    var buffer = Data()
    buffer.reserveCapacity(64 * 1024)
    for try await byte in bytes {
      byteCount += 1
      guard byteCount <= maxBytes else { throw Error.tooLarge }
      buffer.append(byte)
      if buffer.count == 64 * 1024 {
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
      }
    }
    if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
    guard byteCount > 0 else { throw Error.unavailable }
  }

  private static func isArchiveAPIURL(_ url: URL) -> Bool {
    url.scheme == "https" && url.host?.lowercased() == archiveHost && url.user == nil && url.password == nil
  }

  nonisolated static func isTrustedArchiveURL(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
    return host == archiveHost || host.hasSuffix(".archive.org")
  }

  private static func cleanIdentifier(_ value: String?) -> String? {
    guard let value, value.range(of: "^[A-Za-z0-9._-]{1,100}$", options: .regularExpression) != nil else { return nil }
    return value
  }

  private static func safeFileName(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 200 && !value.contains("/") && !value.contains("\\") && !value.contains("..") &&
      !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  private static func string(_ value: Any?) -> String? {
    if let value = value as? String { return value }
    return (value as? [String])?.first
  }

  private static func display(_ value: String?, fallback: String) -> String {
    let candidate = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return String((candidate.isEmpty ? fallback : candidate).prefix(180))
  }

  /// A stable local filename derived from metadata, with neither path syntax nor hidden
  /// characters. The surrounding one-use directory provides uniqueness.
  private static func safeDisplayName(_ value: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "-_"))
    let cleaned = value.unicodeScalars.map { allowed.contains($0) ? String($0) : " " }.joined()
    let words = cleaned.split(whereSeparator: { $0.isWhitespace })
    let title = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    return String((title.isEmpty ? "Public Audio" : title).prefix(80))
  }

  private static func cc0License(_ value: String?) -> String? {
    guard let value else { return nil }
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return cc0LicenseURLs.contains(normalized) ? "CC0 1.0" : nil
  }
}

private final class ArchiveRedirectPolicy: NSObject, URLSessionTaskDelegate {
  nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                              newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    guard let url = request.url, PublicAudioLibrary.isTrustedArchiveURL(url) else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }
}

extension ProjectWindowModel {
  /// Returns CC0 results with opaque, short-lived ids. It never returns archive URLs or paths.
  func searchPublicAudio(_ query: String) async throws -> AgentValue {
    .array(try await PublicAudioLibrary.shared.search(query).map(\.agentValue))
  }

  /// Imports one result selected by its opaque id through the same staging path as Finder import.
  func importPublicAudio(_ id: String) async throws -> AgentValue {
    let item = try await PublicAudioLibrary.shared.download(id)
    defer { try? FileManager.default.removeItem(at: item.file.deletingLastPathComponent()) }
    try Task.checkCancellation()
    try await addLibraryTrack(item.file, action: "Import CC0 Audio")
    return ["title": .string(item.title), "artist": .string(item.artist), "imported": .bool(true), "license": .string("CC0 1.0")]
  }
}
