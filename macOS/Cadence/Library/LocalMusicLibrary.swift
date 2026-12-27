//
//  LocalMusicLibrary.swift
//  Cadence
//

import AVFAudio
import CadenceCore
import CadenceEngine
import Foundation

#if canImport(iTunesLibrary)
import iTunesLibrary
#endif

/// Searches audio that is already stored on this Mac. Search results deliberately contain no
/// paths. A short-lived opaque identifier is the only way to select a result for import.
@MainActor
final class LocalMusicLibrary {

  struct Result: Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let duration: TimeInterval

    var agentValue: AgentValue {
      [
        "id": .string(id), "title": .string(title), "artist": .string(artist),
        "durationSeconds": .double(duration),
      ]
    }
  }

  private struct Candidate: Sendable {
    let url: URL
    let title: String
    let artist: String
    let duration: TimeInterval
  }

  nonisolated private static let audioExtensions: Set<String> = ["aif", "aiff", "caf", "m4a", "mp3", "wav"]
  /// These file types are normally FairPlay, Audible or other protected media. They are never
  /// offered for import, even if a file happens to exist locally.
  nonisolated private static let protectedExtensions: Set<String> = ["aa", "aax", "aaxc", "m4b", "m4p"]

  private let fallbackRoots: [URL]
  private let includeSystemLibrary: Bool
  private var selections: [String: Candidate] = [:]

  init(fallbackRoots: [URL]? = nil) {
    self.fallbackRoots = fallbackRoots ?? Self.defaultRoots
    self.includeSystemLibrary = fallbackRoots == nil
  }

  /// Searches the Music app database when macOS exposes it, then local Music folders. The
  /// filesystem fallback is intentionally bounded and only examines names matching the query.
  func search(_ query: String, limit: Int = 25) async throws -> [Result] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    let candidates = await Self.findCandidates(query: text, includeSystemLibrary: includeSystemLibrary, roots: fallbackRoots, limit: max(1, min(limit, 50)))
    try Task.checkCancellation()
    selections.removeAll()
    var seen = Set<URL>()
    var results: [Result] = []
    for candidate in candidates where seen.insert(candidate.url.standardizedFileURL).inserted {
      let id = UUID().uuidString
      selections[id] = candidate
      results.append(Result(id: id, title: candidate.title, artist: candidate.artist, duration: candidate.duration))
    }
    return results
  }

  /// Resolves only identifiers this instance issued. The source URL remains private to the app.
  func url(for id: String) throws -> URL {
    guard let candidate = selections[id] else {
      throw AgentError.notFound("That local music selection is no longer available. Search your library again.")
    }
    guard Self.isImportableAudio(candidate.url) else {
      selections.removeValue(forKey: id)
      throw AgentError.notPossible("That item is not a readable local audio file. Protected and streaming-only music cannot be imported.")
    }
    return candidate.url
  }

  func result(for id: String) throws -> Result {
    guard let candidate = selections[id] else {
      throw AgentError.notFound("That local music selection is no longer available. Search your library again.")
    }
    return Result(id: id, title: candidate.title, artist: candidate.artist, duration: candidate.duration)
  }

  private static var defaultRoots: [URL] {
    let music = URL.homeDirectory.appending(path: "Music", directoryHint: .isDirectory)
    return [
      music.appending(path: "Music/Media", directoryHint: .isDirectory),
      music.appending(path: "iTunes/iTunes Media", directoryHint: .isDirectory),
    ]
  }

  private nonisolated static func findCandidates(query: String, includeSystemLibrary: Bool, roots: [URL], limit: Int) async -> [Candidate] {
    await Task.detached(priority: .userInitiated) {
      var found = includeSystemLibrary ? musicLibraryCandidates(query: query, limit: limit) : []
      if found.count < limit {
        found += folderCandidates(query: query, roots: roots, limit: limit - found.count)
      }
      return found
    }.value
  }

  private nonisolated static func musicLibraryCandidates(query: String, limit: Int) -> [Candidate] {
    #if canImport(iTunesLibrary)
    guard let library = try? ITLibrary(apiVersion: "1.0") else { return [] }
    var items: [Candidate] = []
    for item in library.allMediaItems {
      guard item.mediaKind == .kindSong, item.locationType == .file,
            !item.isCloud, !item.isDRMProtected, !item.isUserDisabled,
            let url = item.location else { continue }
      let artist = item.artist?.name ?? ""
      guard matches(query, title: item.title, artist: artist), isImportableAudio(url) else { continue }
      items.append(Candidate(url: url, title: item.title, artist: artist, duration: TimeInterval(item.totalTime) / 1_000))
      if items.count == limit { break }
    }
    return items
    #else
    return []
    #endif
  }

  private nonisolated static func folderCandidates(query: String, roots: [URL], limit: Int) -> [Candidate] {
    guard limit > 0 else { return [] }
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isUbiquitousItemKey]
    var result: [Candidate] = []
    for root in roots where FileManager.default.fileExists(atPath: root.path) {
      guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
      for case let url as URL in entries {
        if result.count == limit { return result }
        let title = url.deletingPathExtension().lastPathComponent
        guard matches(query, title: title, artist: ""), isImportableAudio(url) else { continue }
        let duration: TimeInterval
        if let file = try? AVAudioFile(forReading: url) {
          duration = TimeInterval(file.length) / file.fileFormat.sampleRate
        } else {
          duration = 0
        }
        result.append(Candidate(url: url, title: title, artist: "", duration: duration))
      }
    }
    return result
  }

  private nonisolated static func matches(_ query: String, title: String, artist: String) -> Bool {
    "\(title) \(artist)".localizedCaseInsensitiveContains(query)
  }

  private nonisolated static func isImportableAudio(_ url: URL) -> Bool {
    guard url.isFileURL, !url.pathComponents.contains("Apple Music"),
          (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({ $0.isRegularFile == true && $0.isSymbolicLink != true }) == true,
          audioExtensions.contains(url.pathExtension.lowercased()),
          !protectedExtensions.contains(url.pathExtension.lowercased()),
          FileManager.default.isReadableFile(atPath: url.path) else { return false }
    return (try? AVAudioFile(forReading: url)) != nil
  }
}

extension ProjectWindowModel {
  /// Metadata-only local search for the Producer or another local app integration.
  func searchLocalMusic(_ query: String) async throws -> AgentValue {
    let results = try await localMusic.search(query)
    return .array(results.map(\.agentValue))
  }

  /// Imports one result selected from `searchLocalMusic` through the same staging and edit path
  /// used by File > Import Audio. Nothing is uploaded or sent to an AI provider.
  func importLocalMusic(_ id: String) async throws -> AgentValue {
    let result = try localMusic.result(for: id)
    let url = try localMusic.url(for: id)
    try Task.checkCancellation()
    try await addLibraryTrack(url, action: "Import Local Music")
    return ["id": .string(result.id), "title": .string(result.title), "artist": .string(result.artist), "imported": .bool(true)]
  }

  /// Match the new region, even if the importer chose a different track order.
  func addLibraryTrack(_ url: URL, action: String) async throws {
    guard errorMessage == nil else { throw AgentError.notPossible("Dismiss the project alert before importing.") }
    let before = Set(project.tracks.map(\.id))
    await importAudio([url], at: snap(engine.playheadPosition), onTrack: nil, actionName: action)
    if let message = errorMessage {
      errorMessage = nil
      throw AgentError.notPossible(message)
    }
    guard let track = project.tracks.first(where: { !before.contains($0.id) && $0.kind == .audio }),
          let region = track.regions.first else { throw AgentError.notPossible("The audio file could not be imported.") }
    selectTracks([track.id], regions: [region.id])
  }
}
