//
//  StreamingSamplerBounceTests.swift
//  CadenceTests
//

import AVFAudio
import Foundation
import CadenceCore
@testable import CadenceEngine
import Testing

/// An optional local stress test for a deliberately configured sampler library. Rendering a
/// dozen disk-streaming instruments at full speed previously overflowed a sampler disk request
/// queue and caused Core Audio to abort the app.
///
/// This test never searches a home folder, Downloads, mounted volume or installed sound library.
/// To opt in on a machine that has suitable test assets, set
/// `CADENCE_STREAMING_SAMPLER_LIBRARY` to the library root before running this one test.
@MainActor
@Suite(.serialized)
struct StreamingSamplerBounceTests {
  nonisolated private static var library: URL? {
    guard let path = ProcessInfo.processInfo.environment["CADENCE_STREAMING_SAMPLER_LIBRARY"],
          !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
  }
  nonisolated private static let instruments = [
    "Sampler Instruments/Japanese Traditional/Koto.exs",
    "Sampler Instruments/10 World/02 Asian/Japanese Shakuhachi Flute.exs",
    "Sampler Instruments/08 Guitars/01 Acoustic Guitars/Steel String Acoustic 1.exs",
    "Sampler Instruments/06 Pop Strings/Cello (Pizzicato).exs",
    "Sampler Instruments/09 Orchestral/09 Strings/Basses Legato.exs",
    "Sampler Instruments/09 Orchestral/09 Strings/Cellos Legato.exs",
    "Sampler Instruments/09 Orchestral/09 Strings/Violas Legato.exs",
    "Sampler Instruments/09 Orchestral/09 Strings/Violins 1 Legato.exs",
    "Sampler Instruments/09 Orchestral/09 Strings/Violins 2 Legato.exs",
    "Sampler Instruments/09 Orchestral/02 Brass/French Horns Legato.exs",
    "Sampler Instruments/09 Orchestral/08 Choir/Classical Ensemble.exs",
    "Sampler Instruments/09 Orchestral/04 Tuned Percussion/Timpani SingleStrokes.exs",
    "Sampler Instruments/Japanese Traditional/Taiko Drums.exs",
    "Sampler Instruments/09 Orchestral/06 Harp/Harp.exs",
  ]

  nonisolated private static var isEnabled: Bool {
    guard let library else { return false }
    return instruments.allSatisfy { FileManager.default.isReadableFile(atPath: library.appending(path: $0).path(percentEncoded: false)) }
  }

  /// Every track plays overlapping chords on every beat for 32 bars, so many voices stream at once.
  private func song() -> Project {
    let tracks = Self.instruments.enumerated().map { index, path in
      var track = Track(name: path, kind: .softwareInstrument)
      track.channel.instrument = .sampler(SamplerInstrument(libraryID: nil, libraryName: "Logic", path: path))
      var notes: [MIDINote] = []
      for beat in 0..<128 {
        for offset in [0, 4, 7, 12] {
          let pitch = 36 + (index * 3 + beat * 5 + offset) % 48
          notes.append(MIDINote(pitch: pitch, velocity: 100, start: .quarterNotes(Double(beat)), length: .quarterNotes(2)))
        }
      }
      track.regions = [Region(name: "Chords", start: .zero, length: .quarterNotes(128), content: .midi(MIDISequence(notes: notes)))]
      return track
    }
    return Project(tracks: tracks)
  }

  @Test(.enabled(if: isEnabled)) func bouncingManyStreamingSamplersFinishes() async throws {
    let project = song()
    let folder = FileManager.default.temporaryDirectory.appending(path: "StreamingSamplerBounce-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bouncer = ProjectBouncer(project: project) { _ in nil }
    let range = try #require(project.bounceRange)
    let started = ContinuousClock.now
    let result = try await bouncer.bounce(
      range, settings: BounceSettings(bitDepth: .thirtyTwoFloat, includeTail: false), to: folder.appending(path: "Mix.wav"))
    print("Library sampler bounce: \(result.duration) s of music in \(ContinuousClock.now - started), \(Self.footprintMB()) MB in use")
    #expect(result.duration > 60)
    #expect(result.peakDecibels > -60, "The instruments are heard")
  }

  /// The app's memory footprint, as Activity Monitor shows it, in megabytes.
  private static func footprintMB() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return status == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
  }
}
