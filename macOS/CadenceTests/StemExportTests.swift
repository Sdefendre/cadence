//
//  StemExportTests.swift
//  CadenceTests
//

import AVFAudio
import CadenceCore
import CadenceEngine
import Foundation
import Testing

@testable import Cadence

@MainActor
struct StemExportTests {
  private func makeWAV(in folder: URL) throws -> URL {
    let url = folder.appending(path: "Vocals.wav")
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
    buffer.frameLength = 64
    for channel in 0..<2 {
      for frame in 0..<64 { buffer.floatChannelData?[channel][frame] = 0.25 }
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
    file.close()
    return url
  }

  private func window() async throws -> (ProjectWindowModel, Track.ID, URL, URL) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "StemExportTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let document = CadenceDocument(project: Project(tracks: []))
    let reference = try await document.stageAudio(from: makeWAV(in: folder))
    let source = Region(name: "Mix", start: .zero, length: .quarterNotes(16), content: .audio(AudioRegionContent(fileID: reference.id)))
    var stack = Track(name: "Mix Stems", kind: .aux)
    stack.isFolderStack = true
    let stems = ["Drums", "Bass", "Other", "Vocals"].map { name in
      Track(
        name: "Mix \(name)", kind: .audio, channel: ChannelStrip(isMuted: name == "Vocals"),
        regions: [Region(name: "Mix – \(name)", start: .zero, length: source.length, content: .audio(AudioRegionContent(fileID: reference.id)))],
        stackID: stack.id)
    }
    document.editor.load(Project(tracks: [Track(name: "Mix", kind: .audio, regions: [source]), stack] + stems, audioFiles: [reference]))
    let vocals = try #require(stems.last?.id)
    return (ProjectWindowModel(document: document), vocals, document.url(for: reference)!, folder)
  }

  @Test func exportsTheUnmodifiedStemWAVWithoutChangingTheMix() async throws {
    let (window, stemID, source, folder) = try await window()
    defer { window.engine.shutDown(); try? FileManager.default.removeItem(at: folder) }
    let before = window.project
    let destination = folder.appending(path: "Exported Vocals.wav")

    #expect(window.canExportStem(stemID))
    #expect(try window.stemExportSource(for: stemID) == source)
    try window.exportStem(stemID, to: destination)

    #expect(try Data(contentsOf: destination) == Data(contentsOf: source))
    #expect(window.project == before)
    #expect(window.project.track(withID: stemID)?.channel.isMuted == true)
  }

  @Test func onlyASeparatedStemCanUseTheRawWAVExporter() async throws {
    let (window, stemID, _, folder) = try await window()
    defer { window.engine.shutDown(); try? FileManager.default.removeItem(at: folder) }
    let sourceTrack = try #require(window.project.tracks.first?.id)

    #expect(window.canExportStem(stemID))
    #expect(!window.canExportStem(sourceTrack))
    #expect(throws: (any Error).self) { try window.exportStem(sourceTrack, to: folder.appending(path: "Not A Stem.wav")) }
    #expect(throws: (any Error).self) { try window.exportStem(stemID, to: folder.appending(path: "Not WAV.aiff")) }
  }

  @Test func defaultExportRefusesReplacementAndTheConfirmedPathReplacesAtomically() async throws {
    let (window, stemID, source, folder) = try await window()
    defer { window.engine.shutDown(); try? FileManager.default.removeItem(at: folder) }
    let destination = folder.appending(path: "Existing.wav")
    try Data("old file".utf8).write(to: destination)

    #expect(throws: (any Error).self) { try window.exportStem(stemID, to: destination) }
    #expect(try Data(contentsOf: destination) == Data("old file".utf8))
    try window.exportStem(stemID, to: destination, replacingExisting: true)
    #expect(try Data(contentsOf: destination) == Data(contentsOf: source))
  }

  @Test func exportNeverOverwritesAProjectAudioAssetThroughAnAlias() async throws {
    let (window, stemID, source, folder) = try await window()
    defer { window.engine.shutDown(); try? FileManager.default.removeItem(at: folder) }
    let alias = folder.appending(path: "Project Audio Alias.wav")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)
    let before = try Data(contentsOf: source)
    let hardLink = folder.appending(path: "Linked stem.wav")
    try FileManager.default.linkItem(at: source, to: hardLink)
    #expect(throws: (any Error).self) { try window.exportStem(stemID, to: source, replacingExisting: true) }
    #expect(throws: (any Error).self) { try window.exportStem(stemID, to: hardLink, replacingExisting: true) }

    #expect(throws: (any Error).self) { try window.exportStem(stemID, to: alias, replacingExisting: true) }
    #expect(try Data(contentsOf: source) == before)
  }
}
