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
    #expect(!project.tracks[0].channel.isSoloed)
    let reference = try #require(project.track(withID: unrelated.id))
    #expect(reference.channel.isMuted && reference.channel.isSoloed && reference.channel.volume == -8)
    #expect(project.tracks.filter { stemIDs.contains($0.id) }.allSatisfy { !$0.channel.isMuted })
  }

  @Test func comparisonClearsOnlyItsOwnSolosAndCanBeReapplied() throws {
    var (project, source, stemIDs) = split(stems: ["Drums", "Bass", "Other", "Vocals", "Guitar", "Piano"])
    let vocals = try #require(project.track(withID: stemIDs[3]))
    let unrelated = Track(name: "Reference", kind: .audio, channel: ChannelStrip(isSoloed: true))
    project.tracks.append(unrelated)

    try CompareStemMix(regionID: source, mode: .instrumental).apply(to: &project)
    let vocalIndex = try #require(project.trackIndex(for: vocals.id))
    project.tracks[vocalIndex].channel.isSoloed = true
    #expect(CompareStemMix.currentMode(for: source, in: project) == nil)
    #expect(CompareStemMix.needsApply(.instrumental, for: source, in: project))

    try CompareStemMix(regionID: source, mode: .instrumental).apply(to: &project)
    #expect(!project.tracks[vocalIndex].channel.isSoloed)
    #expect(project.tracks[vocalIndex].channel.isMuted)
    #expect(CompareStemMix.currentMode(for: source, in: project) == .instrumental)
    #expect(!CompareStemMix.needsApply(.instrumental, for: source, in: project))
    #expect(project.track(withID: unrelated.id)?.channel.isSoloed == true)
  }

  @Test func comparisonRestoresAudiblePresetsAfterAStemOrSourceWasSoloed() throws {
    var (project, source, stemIDs) = split(stems: ["Drums", "Bass", "Other", "Vocals", "Guitar", "Piano"])
    let sourceTrack = try #require(project.regionLocation(for: source)?.track)
    let vocals = try #require(project.trackIndex(for: stemIDs[3]))

    try CompareStemMix(regionID: source, mode: .instrumental).apply(to: &project)
    project.tracks[vocals].channel.isSoloed = true
    try CompareStemMix(regionID: source, mode: .instrumental).apply(to: &project)
    for id in stemIDs {
      let track = try #require(project.track(withID: id))
      #expect(project.isTrackAudible(id) == !track.name.hasSuffix("Vocals"))
    }

    project.tracks[sourceTrack].channel.isSoloed = true
    try CompareStemMix(regionID: source, mode: .allStems).apply(to: &project)
    #expect(stemIDs.allSatisfy(project.isTrackAudible))

    project.tracks[sourceTrack].channel.isSoloed = true
    try CompareStemMix(regionID: source, mode: .original).apply(to: &project)
    #expect(project.isTrackAudible(project.tracks[sourceTrack].id))
    #expect(project.region(withID: source)?.isMuted == false)
  }

  @Test func soloShortcutUnmutesAPreviouslyMutedVocalStem() throws {
    let (project, _, stemIDs) = split()
    let window = ProjectWindowModel(document: CadenceDocument(project: project))
    defer { window.engine.shutDown() }
    try window.compareStemMix(.instrumental)
    let vocals = try #require(window.project.track(withID: stemIDs[3]))
    #expect(vocals.channel.isMuted)

    let command = try #require(try ProducerCommand.parse("solo vocals", in: window))
    #expect(command.name == "update_track")
    #expect(command.arguments["track"] == .string(vocals.id.uuidString))
    #expect(command.arguments["solo"] == true)
    #expect(command.arguments["mute"] == false)
  }

  @Test func directAndHeaderSolosUnmuteOnlyValidStemTracks() async throws {
    let (project, _, stemIDs) = split()
    let window = ProjectWindowModel(document: CadenceDocument(project: project))
    defer { window.engine.shutDown() }
    try window.compareStemMix(.instrumental)
    let vocals = try #require(window.project.track(withID: stemIDs[3]))

    window.setSolo(vocals.id, isSoloed: true)
    #expect(window.project.track(withID: vocals.id)?.channel.isSoloed == true)
    #expect(window.project.track(withID: vocals.id)?.channel.isMuted == false)

    try window.compareStemMix(.instrumental)
    _ = try await AgentToolbox.call("update_track", arguments: ["track": .string(vocals.id.uuidString), "solo": true], in: window)
    #expect(window.project.track(withID: vocals.id)?.channel.isSoloed == true)
    #expect(window.project.track(withID: vocals.id)?.channel.isMuted == false)

    try window.compareStemMix(.instrumental)
    _ = try await AgentToolbox.call(
      "update_track", arguments: ["track": .string(vocals.id.uuidString), "solo": true, "mute": true], in: window)
    #expect(window.project.track(withID: vocals.id)?.channel.isSoloed == true)
    #expect(window.project.track(withID: vocals.id)?.channel.isMuted == true)

    let ordinary = Track(name: "Muted Reference", kind: .audio, channel: ChannelStrip(isMuted: true))
    window.perform(AddTrack(ordinary))
    _ = try await AgentToolbox.call("update_track", arguments: ["track": .string(ordinary.id.uuidString), "solo": true], in: window)
    #expect(window.project.track(withID: ordinary.id)?.channel.isMuted == true)
    window.setSolo(ordinary.id, isSoloed: false)
    window.setSolo(ordinary.id, isSoloed: true)
    #expect(window.project.track(withID: ordinary.id)?.channel.isMuted == true)
  }

  @Test func stemInfoRejectsUnrelatedAudioAndIdentifiesTheActualStemRegion() throws {
    var (project, source, stemIDs) = split(stems: ["Drums", "Bass", "Other", "Vocals", "Guitar", "Piano"])
    let drum = try #require(project.track(withID: stemIDs[0]))
    let actualRegion = try #require(drum.regions.first)
    let info = try #require(CompareStemMix.stemInfo(for: drum.id, in: project))
    #expect(info.sourceRegionID == source)
    #expect(info.trackID == drum.id)
    #expect(info.regionID == actualRegion.id)
    #expect(info.name == "drums")

    let ordinary = Track(name: "Drums Reference", kind: .audio, regions: [Region(
      name: actualRegion.name, start: actualRegion.start, length: actualRegion.length, content: actualRegion.content)])
    project.tracks.append(ordinary)
    #expect(CompareStemMix.stemInfo(for: ordinary.id, in: project) == nil)
  }
}
