import Foundation
import CadenceEngine
import CadenceCore
import Testing

@testable import Cadence

@MainActor
struct StemComparisonTests {
  private let audio = AudioFileReference(fileName: "Source Mix.wav", sampleRate: 44_100, channelCount: 2, frameCount: 44_100 * 16)

  private func split(stems: [String] = ["Drums", "Bass", "Other", "Vocals"], duplicate: Bool = false) -> (Project, Region.ID, [Track.ID]) {
    let source = Region(name: "Source Mix", start: .zero, length: .quarterNotes(64), content: .audio(AudioRegionContent(fileID: audio.id)))
    let original = Track(name: "Source Mix", kind: .audio, regions: [source])
    var folder = Track(name: "Source Mix Stems", kind: .aux)
    folder.isFolderStack = true
    let stemTracks = stems.map { name in
      Track(name: "Source Mix \(name)", kind: .audio, channel: ChannelStrip(volume: -3),
            regions: [Region(name: "Source Mix – \(name)", start: source.start, length: source.length,
                             content: .audio(AudioRegionContent(fileID: audio.id)))], stackID: folder.id)
    }
    var tracks = [original, folder] + stemTracks
    if duplicate {
      var otherFolder = Track(name: "Source Mix Stems", kind: .aux)
      otherFolder.isFolderStack = true
      tracks.append(otherFolder)
      tracks += stems.map { name in
        Track(name: "Another \(name)", kind: .audio,
              regions: [Region(name: "Source Mix – \(name)", start: source.start, length: source.length,
                               content: .audio(AudioRegionContent(fileID: audio.id)))], stackID: otherFolder.id)
      }
    }
    return (Project(tracks: tracks, audioFiles: [audio]), source.id, stemTracks.map(\.id))
  }

  @Test(arguments: [false, true]) func everyComparisonModeSupportsFourAndSixStems(sixStem: Bool) throws {
    let names = sixStem ? ["Drums", "Bass", "Other", "Vocals", "Guitar", "Piano"] : ["Drums", "Bass", "Other", "Vocals"]
    var (project, source, stemIDs) = split(stems: names)
    let originalLevels = Dictionary(uniqueKeysWithValues: project.tracks.filter { stemIDs.contains($0.id) }.map { ($0.id, $0.channel.volume) })

    try CompareStemMix(regionID: source, mode: .instrumental).apply(to: &project)
    #expect(project.region(withID: source)?.isMuted == true)
    for track in project.tracks where stemIDs.contains(track.id) {
      #expect(track.channel.isMuted == (track.name.hasSuffix("Vocals")))
      #expect(track.channel.volume == originalLevels[track.id])
    }

    try CompareStemMix(regionID: source, mode: .allStems).apply(to: &project)
    #expect(project.region(withID: source)?.isMuted == true)
    #expect(project.tracks.filter { stemIDs.contains($0.id) }.allSatisfy { !$0.channel.isMuted })

    try CompareStemMix(regionID: source, mode: .original).apply(to: &project)
    #expect(project.region(withID: source)?.isMuted == false)
    #expect(project.tracks.filter { stemIDs.contains($0.id) }.allSatisfy { $0.channel.isMuted })
  }

  @Test func resolverAcceptsSourceStemOrOneCompleteSplit() throws {
    let (project, source, stemIDs) = split(stems: ["Drums", "Bass", "Other", "Vocals", "Guitar", "Piano"])
    #expect(CompareStemMix.sourceRegion(for: source, in: project) == source)
    let vocals = try #require(project.track(withID: stemIDs[3])?.regions.first?.id)
    #expect(CompareStemMix.sourceRegion(for: vocals, in: project) == source)
    #expect(CompareStemMix.sourceRegion(for: nil, in: project) == source)
    #expect(CompareStemMix.isAvailable(for: source, in: project))
  }

  @Test func coincidentSourcesCannotBorrowEachOthersStems() throws {
    var (project, source, _) = split()
    let copy = Region(name: "Source Mix", start: .zero, length: .quarterNotes(64), content: .audio(AudioRegionContent(fileID: audio.id)))
    project.tracks.append(Track(name: "Duplicate", kind: .audio, regions: [copy]))
    #expect(CompareStemMix.sourceRegion(for: source, in: project) == nil)
    #expect(CompareStemMix.sourceRegion(for: copy.id, in: project) == nil)
  }

  @Test func incompleteOrAmbiguousStemGroupsLeaveProjectUnchanged() throws {
    var (incomplete, source, _) = split(stems: ["Drums", "Bass", "Other"])
    let beforeIncomplete = incomplete
    #expect(throws: EditError.self) { try CompareStemMix(regionID: source, mode: .allStems).apply(to: &incomplete) }
    #expect(incomplete == beforeIncomplete)

    var (ambiguous, ambiguousSource, _) = split(duplicate: true)
    let beforeAmbiguous = ambiguous
    #expect(!CompareStemMix.isAvailable(for: ambiguousSource, in: ambiguous))
    #expect(throws: EditError.self) { try CompareStemMix(regionID: ambiguousSource, mode: .allStems).apply(to: &ambiguous) }
    #expect(ambiguous == beforeAmbiguous)
  }

  @Test func windowAppliesOneUndoableComparisonAndRecognizesStemSelection() throws {
    let (project, source, stemIDs) = split()
    let window = ProjectWindowModel(document: CadenceDocument(project: project))
    defer { window.engine.shutDown() }
    let undo = UndoManager()
    undo.groupsByEvent = false
    window.undoManager = undo
    window.selectedRegionIDs = [try #require(window.project.track(withID: stemIDs[3])?.regions.first?.id)]
    undo.beginUndoGrouping()
    try window.compareStemMix(.instrumental)
    undo.endUndoGrouping()
    #expect(window.project.region(withID: source)?.isMuted == true)
    #expect(window.project.track(withID: stemIDs[3])?.channel.isMuted == true)
    #expect(undo.undoActionName == "Compare Instrumental")
    undo.undo()
    #expect(window.project.region(withID: source)?.isMuted == false)
    #expect(window.project.tracks.filter { stemIDs.contains($0.id) }.allSatisfy { !$0.channel.isMuted })
  }

  @Test func comparisonPreservesSourceAndUnrelatedTrackMixStates() throws {
    var (project, source, stemIDs) = split()
    project.tracks[0].channel.isMuted = true
    project.tracks[0].channel.isSoloed = true
    let unrelated = Track(name: "Reference", kind: .audio,
                          channel: ChannelStrip(volume: -8, isMuted: true, isSoloed: true))
    project.tracks.append(unrelated)

    try CompareStemMix(regionID: source, mode: .allStems).apply(to: &project)

    #expect(project.tracks[0].channel.isMuted)
    #expect(project.tracks[0].channel.isSoloed)
    let reference = try #require(project.track(withID: unrelated.id))
    #expect(reference.channel.isMuted && reference.channel.isSoloed && reference.channel.volume == -8)
    #expect(project.tracks.filter { stemIDs.contains($0.id) }.allSatisfy { !$0.channel.isMuted })
  }
}
