//
//  StemCommands.swift
//  CadenceCore
//

import Foundation

/// Which version of a separated recording is audible. The source region and the stem tracks
/// are compared without changing their faders, effects or unrelated tracks.
public enum StemMixMode: String, Codable, Sendable, CaseIterable {
  /// The untouched source recording, with all of its separated tracks silent.
  case original
  /// Every separated track except the vocal track.
  case instrumental
  /// Every separated track, with the source recording silent.
  case allStems

  public var displayName: String {
    switch self {
    case .original: "Original"
    case .instrumental: "Instrumental"
    case .allStems: "All Stems"
    }
  }
}

/// Changes the mute and solo state needed to compare a source region with its existing split
/// tracks. It finds the exact sibling stem stack from the names written by `SplitIntoStems`,
/// so it cannot affect a similarly named recording elsewhere in the song.
public struct CompareStemMix: EditCommand {
  public var regionID: Region.ID
  public var mode: StemMixMode

  public init(regionID: Region.ID, mode: StemMixMode) {
    self.regionID = regionID
    self.mode = mode
  }

  public var actionName: String { "Compare \(mode.displayName)" }

  public func apply(to project: inout Project) throws {
    guard let location = project.regionLocation(for: regionID) else { throw EditError.regionNotFound(regionID) }
    let source = project.tracks[location.track].regions[location.region]
    guard case .audio = source.content else {
      throw EditError.invalidValue("Select the original audio region to compare its stems.")
    }
    let matches = try Self.matchingStems(for: source, in: project)
    project.tracks[location.track].regions[location.region].isMuted = mode != .original
    for index in Self.comparisonTrackIndices(sourceTrack: location.track, matches: matches, in: project) {
      project.tracks[index].channel.isSoloed = false
    }
    for match in matches {
      project.tracks[match.track].channel.isMuted = switch mode {
      case .original: true
      case .instrumental: match.name.lowercased() == "vocals"
      case .allStems: false
      }
    }
  }

  /// Whether applying `mode` would restore an incomplete comparison. `currentMode` also
  /// checks the selected comparison's solos, so this does not repeat its matching work.
  public static func needsApply(_ mode: StemMixMode, for id: Region.ID, in project: Project) -> Bool {
    currentMode(for: id, in: project) != mode
  }

  /// A custom set of channel mutes has no selected preset.
  public static func currentMode(for id: Region.ID, in project: Project) -> StemMixMode? {
    guard let location = project.regionLocation(for: id) else { return nil }
    let source = project.tracks[location.track].regions[location.region]
    guard let stems = try? matchingStems(for: source, in: project) else { return nil }
    guard comparisonTrackIndices(sourceTrack: location.track, matches: stems, in: project)
      .allSatisfy({ !project.tracks[$0].channel.isSoloed }) else { return nil }
    let muted = stems.filter { project.tracks[$0.track].channel.isMuted }
    if !source.isMuted { return muted.count == stems.count ? .original : nil }
    if muted.isEmpty { return .allStems }
    if muted.count == 1, muted[0].name == "vocals" { return .instrumental }
    return nil
  }

  /// Reports whether this exact source region has one unambiguous, complete stem group.
  /// The UI can use it to avoid offering a control that would fail after a click.
  public static func isAvailable(for regionID: Region.ID, in project: Project) -> Bool {
    guard let location = project.regionLocation(for: regionID) else { return false }
    let region = project.tracks[location.track].regions[location.region]
    return (try? Self.matchingStems(for: region, in: project)) != nil
  }

  /// A stem inside one complete, unambiguous split made by `SplitIntoStems`. This does not
  /// identify ordinary audio tracks that merely share a stack or a familiar name.
  public struct StemInfo: Sendable, Equatable {
    public var sourceRegionID: Region.ID
    public var trackID: Track.ID
    public var regionID: Region.ID
    public var name: String

    public init(sourceRegionID: Region.ID, trackID: Track.ID, regionID: Region.ID, name: String) {
      self.sourceRegionID = sourceRegionID
      self.trackID = trackID
      self.regionID = regionID
      self.name = name
    }
  }

  /// Finds `trackID` in a complete split. `nil` means it is not a stem, or it could not be
  /// safely associated with exactly one source recording.
  public static func stemInfo(for trackID: Track.ID, in project: Project) -> StemInfo? {
    guard let trackIndex = project.trackIndex(for: trackID) else { return nil }
    let track = project.tracks[trackIndex]
    guard track.kind == .audio, track.stackID != nil else { return nil }
    // Only inspect plausible sources. This also runs when the track menu is built.
    let names = Set(track.regions.compactMap { region -> String? in
      guard let split = region.name.range(of: " – ", options: .backwards),
            knownStemNames.contains(region.name[split.upperBound...].lowercased()) else { return nil }
      return String(region.name[..<split.lowerBound])
    })
    guard !names.isEmpty else { return nil }
    var candidates: [StemInfo] = []
    for source in project.tracks.lazy.flatMap(\.regions) where names.contains(source.name) {
      guard let matches = try? matchingStems(for: source, in: project) else { continue }
      for match in matches where match.track == trackIndex {
        candidates.append(StemInfo(sourceRegionID: source.id, trackID: trackID, regionID: match.regionID, name: match.name))
      }
    }
    return candidates.count == 1 ? candidates[0] : nil
  }

  /// Resolves the source region for a comparison control. A selected source takes priority.
  /// Selecting one of its stems also works. When a small project contains exactly one complete
  /// split, the control stays useful even after the selection has moved elsewhere.
  public static func sourceRegion(for selectedRegionID: Region.ID?, in project: Project) -> Region.ID? {
    guard project.tracks.contains(where: { $0.stackID != nil && $0.kind == .audio }) else { return nil }
    if let selectedRegionID, isAvailable(for: selectedRegionID, in: project) { return selectedRegionID }

    if let selectedRegionID, let location = project.regionLocation(for: selectedRegionID),
       let stem = stemInfo(for: project.tracks[location.track].id, in: project), stem.regionID == selectedRegionID {
      return stem.sourceRegionID
    }

    // Only plausible originals need a full stack lookup. This also keeps a window
    // full of unrelated regions from paying for a scan of the project per region.
    let suffix = " – Vocals"
    let sourceNames = Set(project.tracks.filter { $0.stackID != nil }.flatMap(\.regions).compactMap { region in
      region.name.hasSuffix(suffix) ? String(region.name.dropLast(suffix.count)) : nil
    })
    guard !sourceNames.isEmpty else { return nil }
    let all = project.tracks.flatMap(\.regions).compactMap { region -> Region.ID? in
      guard case .audio = region.content, sourceNames.contains(region.name) else { return nil }
      return isAvailable(for: region.id, in: project) ? region.id : nil
    }
    return all.count == 1 ? all[0] : nil
  }

  private struct StemMatch {
    var track: Int
    var regionID: Region.ID
    var name: String
  }

  private static let requiredStemNames: Set<String> = ["drums", "bass", "other", "vocals"]
  private static let knownStemNames: Set<String> = requiredStemNames.union(["guitar", "piano"])

  private static func matchingStems(for source: Region, in project: Project) throws -> [StemMatch] {
    guard case .audio = source.content else {
      throw EditError.invalidValue("Select the original audio region to compare its stems.")
    }
    // Older projects have no persistent source-to-stem ID. Two coincident clips
    // with identical names cannot be safely distinguished by their labels.
    guard !project.tracks.contains(where: { track in
      track.regions.contains { other in
        guard case .audio = other.content else { return false }
        return other.id != source.id && other.name == source.name && other.start == source.start && other.length == source.length
      }
    }) else { throw EditError.invalidValue("Several source regions match this split.") }
    let prefix = source.name + " – "
    let sourceStackID = project.tracks.first(where: { $0.regions.contains(where: { $0.id == source.id }) })?.stackID
    let generatedStackIDs = Set(project.tracks.compactMap { track -> Track.ID? in
      guard track.isFolderStack, track.name == "\(source.name) Stems" else { return nil }
      return track.id
    })
    let allowedStackIDs = generatedStackIDs.union(sourceStackID.map { [$0] } ?? [])
    var groups: [Track.ID: [StemMatch]] = [:]
    for (trackIndex, track) in project.tracks.enumerated() where track.kind == .audio {
      guard let stackID = track.stackID, allowedStackIDs.contains(stackID) else { continue }
      guard let region = track.regions.first(where: { $0.name.hasPrefix(prefix) && $0.start == source.start && $0.length == source.length }) else { continue }
      let name = String(region.name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard knownStemNames.contains(name) else { continue }
      groups[stackID, default: []].append(StemMatch(track: trackIndex, regionID: region.id, name: name))
    }
    let complete = groups.values.filter { group in
      let names = Set(group.map(\.name))
      return (names == requiredStemNames || names == knownStemNames) && names.count == group.count
    }
    guard complete.count == 1 else {
      throw EditError.invalidValue(complete.isEmpty
        ? "This recording does not have a complete stem stack to compare."
        : "Several stem stacks match this recording. Rename the extra stack before comparing.")
    }
    return complete[0]
  }

  /// The source, each matching stem, and only the folder stacks that route this comparison.
  /// A comparison must clear their solos to make its three promised mixes audible, while
  /// leaving a solo on a reference track or another split untouched.
  private static func comparisonTrackIndices(sourceTrack: Int, matches: [StemMatch], in project: Project) -> Set<Int> {
    var indices: Set<Int> = [sourceTrack]
    for match in matches {
      indices.insert(match.track)
      if let stackID = project.tracks[match.track].stackID, let index = project.trackIndex(for: stackID) {
        indices.insert(index)
      }
    }
    if let stackID = project.tracks[sourceTrack].stackID, let index = project.trackIndex(for: stackID) {
      indices.insert(index)
    }
    return indices
  }
}

/// Logic's Stem Splitter result: each stem of an audio region on its own new audio track,
/// in a folder stack below the region's track (or in the region's stack, if its track is
/// already in one), each stem's region where the original was. The original region is muted
/// (or left playing), so the stems can be compared with it.
public struct SplitIntoStems: EditCommand {
  public struct Stem: Sendable {
    public var name: String
    public var file: AudioFileReference

    public init(name: String, file: AudioFileReference) {
      self.name = name
      self.file = file
    }
  }

  public var regionID: Region.ID
  public var stems: [Stem]
  /// The new tracks, one per stem, without regions (the app makes them with the settings'
  /// defaults); and the folder stack's main track (an aux track).
  public var newTracks: [Track]
  public var stack: Track
  public var mutesOriginal: Bool

  public init(_ regionID: Region.ID, stems: [Stem], into newTracks: [Track], stack: Track, mutesOriginal: Bool = true) {
    self.regionID = regionID
    self.stems = stems
    self.newTracks = newTracks
    self.stack = stack
    self.mutesOriginal = mutesOriginal
  }

  public var actionName: String { "Split into Stems" }

  public func apply(to project: inout Project) throws {
    guard let location = project.regionLocation(for: regionID) else { throw EditError.regionNotFound(regionID) }
    let track = project.tracks[location.track]
    let region = track.regions[location.region]
    guard case .audio = region.content else {
      throw EditError.invalidValue("Only audio regions can be split into stems.")
    }
    guard stems.count == newTracks.count, !stems.isEmpty else { throw EditError.invalidValue("There are no stems to add.") }
    for stem in stems { try AddAudioFile(stem.file).apply(to: &project) }

    var tracks: [Track] = []
    for (stem, newTrack) in zip(stems, newTracks) {
      var stemTrack = newTrack
      stemTrack.regions = [Region(
        name: "\(region.name) – \(stem.name)", start: region.start, length: region.length,
        content: .audio(AudioRegionContent(fileID: stem.file.id)))]
      tracks.append(stemTrack)
    }
    // After the region's track, and after its subtracks if it's a stack.
    var insertion = location.track + 1
    while insertion < project.tracks.count, project.tracks[insertion].stackID == track.id { insertion += 1 }
    if let stackID = track.stackID {
      // Already in a stack (they can't nest): the stems join it.
      let isSumming = project.track(withID: stackID)?.isSummingStack == true
      for index in tracks.indices {
        tracks[index].stackID = stackID
        if isSumming { tracks[index].channel.output = .track(stackID) }
      }
      project.tracks.insert(contentsOf: tracks, at: insertion)
    } else {
      var folder = stack
      folder.isFolderStack = true
      folder.stackID = nil
      guard folder.kind == .aux, project.trackIndex(for: folder.id) == nil else {
        throw EditError.invalidValue("The stems' folder must be a new aux track.")
      }
      for index in tracks.indices { tracks[index].stackID = folder.id }
      project.tracks.insert(contentsOf: [folder] + tracks, at: insertion)
    }
    if mutesOriginal {
      project.tracks[location.track].regions[location.region].isMuted = true
    }
  }
}
