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

/// Changes only the mute state needed to compare a source region with its existing split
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
    for match in matches {
      project.tracks[match.track].channel.isMuted = switch mode {
      case .original: true
      case .instrumental: match.name.lowercased() == "vocals"
      case .allStems: false
      }
    }
  }

  /// A custom set of channel mutes has no selected preset.
  public static func currentMode(for id: Region.ID, in project: Project) -> StemMixMode? {
    guard let source = project.region(withID: id), let stems = try? matchingStems(for: source, in: project) else { return nil }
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

  /// Resolves the source region for a comparison control. A selected source takes priority.
  /// Selecting one of its stems also works. When a small project contains exactly one complete
  /// split, the control stays useful even after the selection has moved elsewhere.
  public static func sourceRegion(for selectedRegionID: Region.ID?, in project: Project) -> Region.ID? {
    guard project.tracks.contains(where: { $0.stackID != nil && $0.kind == .audio }) else { return nil }
    if let selectedRegionID, isAvailable(for: selectedRegionID, in: project) { return selectedRegionID }

    if let selectedRegionID, let location = project.regionLocation(for: selectedRegionID) {
      let selected = project.tracks[location.track].regions[location.region]
      for stem in knownStemNames {
        let suffix = " – \(stem.capitalized)"
        guard selected.name.hasSuffix(suffix) else { continue }
        let name = String(selected.name.dropLast(suffix.count))
        let candidates = sourceRegions(named: name, in: project)
        if candidates.count == 1 { return candidates[0] }
      }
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
    var name: String
  }

  private static let requiredStemNames: Set<String> = ["drums", "bass", "other", "vocals"]
  private static let knownStemNames: Set<String> = requiredStemNames.union(["guitar", "piano"])

  private static func sourceRegions(named name: String, in project: Project) -> [Region.ID] {
    project.tracks.flatMap(\.regions).compactMap { region in
      region.name == name && isAvailable(for: region.id, in: project) ? region.id : nil
    }
  }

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
      groups[stackID, default: []].append(StemMatch(track: trackIndex, name: name))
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
