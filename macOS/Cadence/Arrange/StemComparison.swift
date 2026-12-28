//
//  StemComparison.swift
//  Cadence
//

import CadenceCore

extension ProjectWindowModel {
  /// The source region whose existing stem group can be compared. The resolver also accepts a
  /// selected stem, and falls back to the only complete split in a small project.
  var stemComparisonTarget: Region.ID? {
    guard project.tracks.contains(where: { $0.stackID != nil && $0.kind == .audio }) else { return nil }
    let selected = selectedRegionIDs.count == 1 ? selectedRegionIDs.first : nil
    if let source = CompareStemMix.sourceRegion(for: selected, in: project) { return source }

    let sources = selectedTrackIDs.flatMap { trackID in
      project.track(withID: trackID)?.regions.compactMap { region in
        CompareStemMix.sourceRegion(for: region.id, in: project)
      } ?? []
    }
    let unique = Set(sources)
    return unique.count == 1 ? unique.first : nil
  }

  /// Compares the selected recording with its already separated stems. The project editor
  /// validates the whole mute-state change on a copy first, so failed comparison changes do
  /// not leave a partly switched mix behind.
  func compareStemMix(_ mode: StemMixMode) throws {
    guard let source = stemComparisonTarget else {
      throw AgentError.notPossible("Select an original recording or one of its stem tracks to compare stems.")
    }
    if CompareStemMix.currentMode(for: source, in: project) == mode { return }
    try document.editor.perform(CompareStemMix(regionID: source, mode: mode), undoManager: undoManager)
    projectDidChange()
    selectedRegionIDs = [source]
    if let location = project.regionLocation(for: source) {
      selectedTrackID = project.tracks[location.track].id
    }
  }
}
