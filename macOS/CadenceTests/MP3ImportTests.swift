import Foundation
import CadenceCore
import CadenceEngine
import Testing

@testable import Cadence

@MainActor
struct MP3ImportTests {
  // The short, synthetic test tone from Cadence's original decoder suite.
  private final class FixtureBundle {}

  @Test func importingAnMP3StagesTheOriginalAndBuildsANonSilentWaveform() async throws {
    let bundle = Bundle(for: FixtureBundle.self)
    let mp3 = try #require(bundle.url(forResource: "original-tone", withExtension: "mp3"))
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    await window.importAudio([mp3], at: .zero, onTrack: nil)
    #expect(window.errorMessage == nil)
    #expect(window.project.tracks.count == 1)
    let file = try #require(window.project.audioFiles.first)
    let staged = try #require(window.document.url(for: file))
    #expect(staged != mp3)
    #expect(try Data(contentsOf: staged) == Data(contentsOf: mp3))
    #expect(file.sampleRate == 44_100)
    #expect(file.channelCount == 1)
    #expect((0.1...0.5).contains(Double(file.frameCount) / file.sampleRate))
    let region = try #require(window.project.tracks.first?.regions.first)
    guard case .audio(let audio) = region.content else {
      Issue.record("Expected a playable audio region")
      return
    }
    #expect(audio.fileID == file.id)
    #expect(region.start == .zero && region.length > .zero)
    window.waveforms.load(file, from: staged)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while window.waveforms.waveforms[file.id] == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let overview = try #require(window.waveforms.waveforms[file.id])
    #expect(overview.sampleRate == file.sampleRate)
    #expect(overview.peaks.allSatisfy { $0.isFinite })
    #expect(overview.peak(fromFrame: 0, toFrame: file.frameCount) > 0.01)
  }

  @Test func unreadableMP3LeavesNoTrackOrAudioReference() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp3")
    try Data("invalid audio".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    let original = window.project
    await window.importAudio([file], at: .zero, onTrack: nil)
    #expect(window.errorMessage != nil)
    #expect(window.project == original)
  }
}
