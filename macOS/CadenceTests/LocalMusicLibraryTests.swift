//
//  LocalMusicLibraryTests.swift
//  CadenceTests
//

import AVFAudio
import Foundation
import CadenceCore
import CadenceEngine
import Testing

@testable import Cadence

@MainActor
struct LocalMusicLibraryTests {
  @Test func findsSyntheticLocalAudioAndReturnsAnOpaqueSelection() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "CadenceLocalMusic-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let song = folder.appending(path: "Practice Song.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let file = try AVAudioFile(forWriting: song, settings: format.settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_410)!
    buffer.frameLength = 4_410
    buffer.floatChannelData?[0].initialize(repeating: 0, count: 4_410)
    try file.write(from: buffer)
    file.close()
    _ = FileManager.default.createFile(atPath: folder.appending(path: "Protected.m4p").path, contents: Data())

    let library = LocalMusicLibrary(fallbackRoots: [folder])
    let matches = try await library.search("practice")
    #expect(matches.count == 1)
    let match = try #require(matches.first)
    #expect(match.title == "Practice Song")
    #expect(!match.id.contains(folder.path))
    let resolved = try library.url(for: match.id)
    #expect(resolved.resolvingSymlinksInPath().path == song.resolvingSymlinksInPath().path)
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    try await window.addLibraryTrack(resolved, action: "Import Local Music")
    #expect(window.project.tracks.count == 1)
    #expect(window.stemSplitTarget != nil)
    #expect(window.selectedTrack?.name == "Practice Song")
    let protected = try await library.search("protected")
    #expect(protected.isEmpty)
  }
}
