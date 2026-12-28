//
//  DraftPlaybackSafetyTests.swift
//  CadenceTests
//

import CadenceCore
@testable import CadenceEngine
import Testing

@MainActor
struct DraftPlaybackSafetyTests {
  @Test func playbackOnlyEngineKeepsInputMonitoringDisabledAcrossUpdates() {
    var track = Track(name: "Vocal", kind: .audio)
    track.isInputMonitored = true
    let project = Project(tracks: [track])
    let engine = PlaybackEngine(project: project, locateAudioFile: { _ in nil }, inputMonitoringEnabled: false)
    defer { engine.shutDown() }

    // The persisted track flag remains intact, but this engine cannot take ownership of the
    // hardware input when it is created or when the draft is edited.
    #expect(engine.inputMonitoringEnabled == false)
    #expect(engine.isInputMonitoring == false)
    #expect(engine.project.tracks[0].isInputMonitored)
    engine.update(project: project)
    #expect(engine.inputMonitoringEnabled == false)
    #expect(engine.isInputMonitoring == false)
    #expect(engine.project.tracks[0].isInputMonitored)
  }
}
