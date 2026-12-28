//
//  TimelineEditTests.swift
//  CadenceCoreTests
//

import Foundation
import Testing
@testable import CadenceCore

/// The section edits between the locators and the arrangement-marker edits move time the
/// same way: regions are cut at the edges, and chords, tempo, meter and key go with the music.
struct TimelineEditTests {
  private let bar = Tick(3840)

  /// A four-bar song: one two-bar region from the start, sections Intro (bar 1), Verse
  /// (bar 2) and Chorus (bars 3–4), chords C, F, G, Am at each bar, and tempos 120, 100 (from
  /// bar 2) and 140 (from bar 3).
  private func song() throws -> Project {
    let region = Region(name: "Keys", start: .zero, length: bar * 2, content: .midi(MIDISequence()))
    var project = Project(tracks: [Track(name: "Keys", kind: .softwareInstrument, regions: [region])])
    project.arrangement = [
      ArrangementSection(name: "Intro", start: .zero, length: bar),
      ArrangementSection(name: "Verse", start: bar, length: bar),
      ArrangementSection(name: "Chorus", start: bar * 2, length: bar * 2),
    ]
    project.chords = ["C", "F", "G", "Am"].enumerated().map { ChordChange(position: bar * Int64($0), chord: Chord(name: $1)!) }
    try project.tempoMap.setTempo(100, at: bar)
    try project.tempoMap.setTempo(140, at: bar * 2)
    return project
  }

  private func section(_ name: String, in project: Project) throws -> ArrangementSection {
    try #require(project.arrangement.first { $0.name == name })
  }

  private func chords(_ project: Project) -> [String] {
    project.chords.map { "\($0.chord.description)@\($0.position.rawValue / bar.rawValue)" }
  }

  private func tempos(_ project: Project) -> [String] {
    project.tempoMap.tempoChanges.map { "\(Int($0.bpm))@\($0.position.rawValue / bar.rawValue)" }
  }

  @Test func deletingAnArrangementSectionCutsRegionsAtItsEdges() throws {
    var project = try song()
    try DeleteArrangementSection(section("Verse", in: project).id).apply(to: &project)
    #expect(project.tracks[0].regions.map(\.length) == [bar], "The part of the region in the Verse goes with it")
    #expect(chords(project) == ["C@0", "G@1", "Am@2"])
    #expect(tempos(project) == ["120@0", "140@1"])
  }

  @Test func cuttingASectionMatchesDeletingTheSameArrangementSection() throws {
    var deleted = try song(), cut = try song()
    try DeleteArrangementSection(section("Verse", in: deleted).id).apply(to: &deleted)
    try CutSection(bar..<(bar * 2)).apply(to: &cut)
    #expect(chords(cut) == chords(deleted) && tempos(cut) == tempos(deleted))
    #expect(cut.tracks[0].regions.map(\.length) == deleted.tracks[0].regions.map(\.length))
  }

  @Test func whatPlaysAfterACutKeepsPlaying() throws {
    var project = try song()
    // Cut from halfway through the Verse: the second half still plays F at 100 BPM.
    try CutSection(bar..<(bar + Tick(1920))).apply(to: &project)
    #expect(chords(project).first { $0.hasPrefix("F") } != nil, "F still plays after the cut")
    #expect(project.tempoMap.tempo(at: bar) == 100)
    #expect(project.tempoMap.tempo(at: bar + Tick(1920)) == 140, "The Chorus tempo moved back with it")
  }

  @Test func duplicatingASectionCopiesItsChordsAndTempo() throws {
    var project = try song()
    try DuplicateArrangementSection(section("Verse", in: project).id).apply(to: &project)
    #expect(chords(project) == ["C@0", "F@1", "F@2", "G@3", "Am@4"])
    #expect(tempos(project) == ["120@0", "100@1", "140@3"], "The copy plays at 100; the Chorus keeps 140")
    #expect(project.tracks[0].regions.map(\.start) == [.zero, bar, bar * 2], "The Verse's part of the region is copied")
  }

  @Test func repeatingASectionMatchesDuplicatingIt() throws {
    var duplicated = try song(), repeated = try song()
    try DuplicateArrangementSection(section("Verse", in: duplicated).id).apply(to: &duplicated)
    try RepeatSection(bar..<(bar * 2)).apply(to: &repeated)
    #expect(chords(repeated) == chords(duplicated) && tempos(repeated) == tempos(duplicated))
  }

  @Test func movingASectionTakesItsChordsTempoAndMeter() throws {
    var project = try song()
    try project.tempoMap.setTimeSignature(TimeSignature(beatsPerBar: 3, beatUnit: 4), atBarIndex: 1)
    try project.tempoMap.setTimeSignature(.fourFour, atBarIndex: 2)
    let threeFour = TimeSignature(beatsPerBar: 3, beatUnit: 4).ticksPerBar
    // Bars: Intro 4/4, Verse 3/4, Chorus 4/4 ×2. Move the Verse to the end.
    var sections = project.arrangement
    sections[1].length = threeFour
    sections[2].start = bar + threeFour
    project.arrangement = sections
    project.chords[2].position = bar + threeFour
    project.chords[3].position = bar * 2 + threeFour
    project.tempoMap.removeTempoChange(at: bar * 2)
    try project.tempoMap.setTempo(140, at: bar + threeFour)

    try MoveArrangementSection(section("Verse", in: project).id, toIndex: 2).apply(to: &project)
    #expect(project.arrangement.map(\.name) == ["Intro", "Chorus", "Verse"])
    let verse = try section("Verse", in: project)
    #expect(verse.start == bar * 3)
    #expect(project.tempoMap.timeSignature(atBarIndex: 3).beatsPerBar == 3, "The Verse is still in 3/4")
    #expect(project.tempoMap.timeSignature(atBarIndex: 1).beatsPerBar == 4)
    #expect(project.tempoMap.tempo(at: verse.start) == 100 && project.tempoMap.tempo(at: bar) == 140)
    #expect(project.chords.last { $0.position <= verse.start }?.chord.description == "F")
  }

  // MARK: - Loops

  /// Eight bars with a two-bar riff looped through them (its notes are bar 1's C and bar 2's
  /// D) and a pad in bars 5–8.
  private func loopedSong(loopedLength: Tick? = Tick(3840) * 8) -> Project {
    let notes = [60, 62].enumerated().map { MIDINote(pitch: $1, start: bar * Int64($0), length: Tick(960)) }
    let riff = Region(
      name: "Riff", start: .zero, length: bar * 2, content: .midi(MIDISequence(notes: notes)), isLooped: true, loopedLength: loopedLength)
    let pad = Region(name: "Pad", start: bar * 4, length: bar * 4, content: .midi(MIDISequence()))
    var project = Project(tracks: [
      Track(name: "Keys", kind: .softwareInstrument, regions: [riff]), Track(name: "Pad", kind: .softwareInstrument, regions: [pad]),
    ])
    project.endPosition = bar * 8
    return project
  }

  /// The riff's note in each bar ("-" where it's silent).
  private func riff(_ project: Project, bars: Int) -> String {
    var heard = Array(repeating: "-", count: bars)
    for region in project.playedRegions(of: project.tracks[0]) {
      for note in region.playedNotes where note.start >= .zero && note.start < region.length {
        let index = Int((region.start + note.start).rawValue / bar.rawValue)
        if index < bars { heard[index] = note.pitch == 60 ? "C" : "D" }
      }
    }
    return heard.joined()
  }

  @Test(arguments: [true, false]) func silenceInterruptsALoop(hasLoopEnd: Bool) throws {
    var project = hasLoopEnd ? loopedSong() : loopedSong(loopedLength: nil)
    #expect(riff(project, bars: 8) == "CDCDCDCD")
    try InsertSilence((bar * 4)..<(bar * 6)).apply(to: &project)
    project.endPosition = bar * 12
    #expect(riff(project, bars: 12) == "CDCD--CDCD--", "It carries on after the silence, for as long as before")
  }

  @Test func silenceInsideARepeatPicksUpWhereItLeftOff() throws {
    var project = loopedSong()
    try InsertSilence((bar * 3)..<(bar * 4)).apply(to: &project)
    project.endPosition = bar * 12
    #expect(riff(project, bars: 12) == "CDC-DCDCD---")
    // Inside the region itself, before it first repeats.
    project = loopedSong()
    try InsertSilence(bar..<(bar * 2)).apply(to: &project)
    project.endPosition = bar * 12
    #expect(riff(project, bars: 12) == "C-DCDCDCD---")
  }

  @Test func cuttingASectionShortensTheLoopsThroughIt() throws {
    var project = loopedSong()
    try CutSection((bar * 2)..<(bar * 5)).apply(to: &project)
    #expect(riff(project, bars: 8) == "CDDCD---", "What played after the cut still does, and stops with the song")
  }

  @Test func repeatingASectionRepeatsTheLoopsThroughIt() throws {
    var project = loopedSong()
    try RepeatSection((bar * 4)..<(bar * 6)).apply(to: &project)
    project.endPosition = bar * 12
    #expect(riff(project, bars: 12) == "CDCDCDCDCD--")
  }

  @Test func movedSectionsTakeTheirPartOfALoop() throws {
    var project = loopedSong()
    project.tracks[0].regions[0].start = bar * 2
    project.tracks[0].regions[0].loopedLength = nil
    project.arrangement = [
      ArrangementSection(name: "Intro", start: .zero, length: bar * 2), ArrangementSection(name: "Verse", start: bar * 2, length: bar * 4),
      ArrangementSection(name: "Outro", start: bar * 6, length: bar * 2),
    ]
    #expect(riff(project, bars: 8) == "--CDCDCD")
    try MoveArrangementSection(section("Outro", in: project).id, toIndex: 0).apply(to: &project)
    #expect(riff(project, bars: 8) == "CD--CDCD", "The Intro is still silent")
  }

  /// Two looped regions on one track, `first` and `second` (start and length in beats), in a
  /// song of 20 beats. Each beat of a region has its own note, from C up.
  private func overlappingLoops(_ first: (start: Int64, length: Int64), _ second: (start: Int64, length: Int64)) -> Project {
    let beat = Tick(960)
    func loop(_ name: String, _ place: (start: Int64, length: Int64)) -> Region {
      let notes = (0..<place.length).map { MIDINote(pitch: 60 + Int($0), start: beat * $0, length: beat) }
      return Region(
        name: name, start: beat * place.start, length: beat * place.length, content: .midi(MIDISequence(notes: notes)), isLooped: true)
    }
    var project = Project(tracks: [Track(name: "Keys", kind: .softwareInstrument, regions: [loop("A", first), loop("B", second)])])
    project.endPosition = beat * 20
    return project
  }

  /// Which beat of itself the region called `name` (with all its pieces) plays at each beat.
  private func beats(of name: String, in project: Project, count: Int) -> String {
    var heard = Array(repeating: "-", count: count)
    for region in project.playedRegions(of: project.tracks[0]) where region.name == name {
      for note in region.playedNotes where note.start >= .zero && note.start < region.length {
        let index = Int((region.start + note.start).rawValue / 960)
        if index < count { heard[index] = String(note.pitch - 60) }
      }
    }
    return heard.joined()
  }

  /// Loops stop at the next region that starts after their first pass, which the pieces of
  /// another loop mustn't become.
  @Test(arguments: [
    (first: (start: Int64(0), length: Int64(2)), second: (start: Int64(1), length: Int64(10)), silence: 5),
    (first: (start: 0, length: 2), second: (start: 1, length: 3), silence: 6),
    (first: (start: 0, length: 10), second: (start: 6, length: 2), silence: 5),
  ])
  func overlappingLoopsDontStopEachOther(
    first: (start: Int64, length: Int64), second: (start: Int64, length: Int64), silence: Int
  ) throws {
    let before = overlappingLoops(first, second)
    var project = before
    try InsertSilence((Tick(960) * Int64(silence))..<(Tick(960) * Int64(silence + 1))).apply(to: &project)
    project.endPosition = Tick(960) * 21
    for name in ["A", "B"] {
      let played = beats(of: name, in: before, count: 20)
      #expect(beats(of: name, in: project, count: 21) == played.prefix(silence) + "-" + played.dropFirst(silence), "\(name)")
    }
  }
}
