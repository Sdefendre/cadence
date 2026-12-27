//
//  PublicAudioLibraryTests.swift
//  CadenceTests
//

import Foundation
@testable import Cadence
import Testing

@Suite(.serialized)
struct PublicAudioLibraryTests {
  private let searchJSON = Data(#"""
  {"response":{"docs":[
    {"identifier":"cc0-loop-001","title":"Open Beat","creator":"Public Artist","licenseurl":"https://creativecommons.org/publicdomain/zero/1.0/"},
    {"identifier":"protected-loop","title":"Excluded","creator":"Unknown","licenseurl":"https://creativecommons.org/licenses/by/4.0/"}
  ]}}
  """#.utf8)

  @Test func searchReturnsOnlyOpaqueCC0Selections() async throws {
    let library = PublicAudioLibrary(fetch: { url in
      #expect(url.scheme == "https")
      #expect(url.host == "archive.org")
      #expect(url.path == "/advancedsearch.php")
      let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
      let query = try #require(fields?.first(where: { $0.name == "q" })?.value)
      #expect(query.contains("mediatype:audio"))
      #expect(query.contains(#"format:"VBR MP3""#))
      #expect(query.contains("licenseurl:"))
      return searchJSON
    }, download: { _, _ in Issue.record("Search never downloads audio") })

    let matches = try await library.search("open beat")
    #expect(matches.count == 1)
    #expect(matches[0].title == "Open Beat")
    #expect(matches[0].artist == "Public Artist")
    #expect(matches[0].license == "CC0 1.0")
    #expect(matches[0].token != matches[0].identifier)
  }

  @Test func downloadRechecksTheLicenseBeforeCallingDownloader() async throws {
    let metadataWithoutCC0 = Data(#"""
    {"metadata":{"licenseurl":"https://creativecommons.org/licenses/by/4.0/"},
     "files":[{"name":"beat.mp3","format":"VBR MP3","size":"1000"}]}
    """#.utf8)
    let library = PublicAudioLibrary(fetch: { url in
      url.path == "/advancedsearch.php" ? searchJSON : metadataWithoutCC0
    }, download: { _, _ in Issue.record("Unlicensed audio must not download") })
    let token = try await library.search("open beat")[0].token
    await #expect(throws: PublicAudioLibrary.Error.self) { try await library.download(token) }
  }

  @Test func redirectsStayOnTheArchiveService() throws {
    for path in ["https://archive.org/download/test", "https://ia800001.us.archive.org/1/file.mp3"] {
      #expect(PublicAudioLibrary.isTrustedArchiveURL(try #require(URL(string: path))))
    }
    for path in ["https://archive.org.example.org/file", "https://example.org", "http://archive.org", "https://user@archive.org", "https://archive.org:8000"] {
      #expect(!PublicAudioLibrary.isTrustedArchiveURL(try #require(URL(string: path))))
    }
  }

  @Test func aTokenCannotBecomeAnArbitraryDownloadURL() async throws {
    let library = PublicAudioLibrary(fetch: { _ in searchJSON }, download: { _, _ in
      Issue.record("Unknown tokens must not download")
    })
    await #expect(throws: PublicAudioLibrary.Error.self) {
      try await library.download("https://example.com/track.mp3")
    }
  }

  @Test func approvedSelectionStagesOnlyOneVerifiedFile() async throws {
    let catalog = searchJSON
    let metadata = Data(#"""
    {"metadata":{"licenseurl":"https://creativecommons.org/publicdomain/zero/1.0/"},
     "files":[{"name":"../invalid.mp3","format":"MP3","size":"1000"},
              {"name":"Demo 01.mp3","format":"VBR MP3","size":"1000"}]}
    """#.utf8)
    let library = PublicAudioLibrary(fetch: { url in
      url.path == "/advancedsearch.php" ? catalog : metadata
    }, download: { remote, file in
      #expect(remote.host == "archive.org")
      #expect(remote.lastPathComponent == "Demo 01.mp3")
      try Data(repeating: 0, count: 1000).write(to: file)
    })
    let token = try await library.search("open beat")[0].token
    let item = try await library.download(token)
    defer { try? FileManager.default.removeItem(at: item.file.deletingLastPathComponent()) }
    #expect(item.file.lastPathComponent == "Open Beat.mp3")
    #expect(FileManager.default.fileExists(atPath: item.file.path))
    await #expect(throws: PublicAudioLibrary.Error.expiredSelection) { try await library.download(token) }
  }
}
