import Foundation
import CadenceCore
import CadenceEngine

extension ProjectWindowModel: StudioSession {
  var workspaceState: AgentValue {
    let tracks = project.tracks.filter { selectedTrackIDs.contains($0.id) }
    let regions = project.tracks.flatMap(\.regions).filter { selectedRegionIDs.contains($0.id) }
    return [
      "selectedTracks": .array(tracks.map { .string($0.name) }),
      "selectedTrackIDs": .array(tracks.map { .string(String($0.id.uuidString.lowercased().prefix(8))) }),
      "selectedRegions": .array(regions.map { .string(String($0.id.uuidString.prefix(8))) }),
      "panels": .array(StudioPanel.allCases.filter(panelVisible).map { .string($0.rawValue) }),
      "tool": .string(tool.rawValue), "recording": .bool(engine.isRecording),
      "metronome": .bool(project.isMetronomeEnabled), "cycle": .bool(project.cycle.isEnabled),
      "autopunch": .bool(project.punch.isEnabled), "replace": .bool(project.isReplaceRecording)
    ]
  }

  private func panelVisible(_ panel: StudioPanel) -> Bool {
    switch panel {
    case .mixer: bottomPane == .mixer
    case .editor: isEditorVisible
    case .smartControls: bottomPane == .smartControls
    case .inspector: isInspectorVisible
    case .library: isLibraryVisible
    case .loops: isLoopBrowserVisible
    case .automation: isAutomationVisible
    case .globalTracks: isGlobalTracksVisible
    }
  }

  func setPanel(_ panel: StudioPanel, visible: Bool) {
    guard panelVisible(panel) != visible else { return }
    switch panel {
    case .mixer: toggleMixer()
    case .editor: toggleEditor()
    case .smartControls: toggleSmartControls()
    case .inspector: toggleInspector()
    case .library: toggleLibrary()
    case .loops: toggleLoopBrowser()
    case .automation: toggleAutomation()
    case .globalTracks: toggleGlobalTracks()
    }
  }

  func selectTracks(_ tracks: [Track.ID], regions: [Region.ID]) {
    selectedTrackID = tracks.first
    selectedTrackIDs = Set(tracks)
    selectedRegionIDs = Set(regions)
    activeEditingArea = .tracks
    for track in project.tracks where selectedTrackIDs.contains(track.id) {
      if let stack = track.stackID { collapsedStackIDs.remove(stack) }
      if track.isHidden { showsHiddenTracks = true }
    }
    if let region = regions.first, isEditorVisible { openEditor(for: region) }
  }

  func seek(to position: Tick) {
    engine.locate(to: position)
  }

  func runStudioAction(_ action: StudioAction) async throws {
    guard errorMessage == nil else { throw AgentError.notPossible("Dismiss the project alert first.") }
    switch action {
    case .importAudio: activeImporter = .audio
    case .importMIDI: activeImporter = .midi
    case .exportTracks:
      guard bounce == nil else {
        throw AgentError.notPossible("Finish or close the current audio export first.")
      }
      showExportAllTracks()
    case .exportMIDI: isShowingMIDIExporter = true
    case .exportDAWProject: exportDAWProject()
    case .exportScorePDF, .exportMusicXML:
      guard scoreRegion != nil else { throw AgentError.notPossible("Select a score region first.") }
      if action == .exportScorePDF { exportScorePDF() } else { exportScoreMusicXML() }
    case .bounceInPlace:
      guard bounceInPlaceTarget != nil else { throw AgentError.notPossible("Select a track or region to bounce.") }
      showBounceInPlace()
    case .stripSilence:
      guard !selectedAudioRegionIDs.isEmpty else { throw AgentError.notPossible("Select an audio region first.") }
      showStripSilence()
    case .mastering: showMastering()
    case .saveTemplate: isShowingSaveTemplate = true
    case .record:
      guard !engine.isRecording else { throw AgentError.notPossible("Already recording.") }
      await engine.record()
      guard engine.isRecording else { throw AgentError.notPossible("Recording did not start. Check the armed tracks and audio input.") }
    case .stopRecording:
      guard engine.isRecording else { throw AgentError.notPossible("No recording is running.") }
      engine.stop()
    case .capturePerformance: captureAsRecording()
    case .toggleMetronome: toggleMetronome()
    case .toggleCycle: toggleCycle()
    case .toggleAutopunch: toggleAutopunch()
    case .toggleReplace: toggleReplaceRecording()
    case .previousMarker: goToMarker(forward: false)
    case .nextMarker: goToMarker(forward: true)
    case .previousBar: moveByBars(-1)
    case .nextBar: moveByBars(1)
    case .beginning: goToBeginning()
    case .zoomIn: zoom(by: 1.5)
    case .zoomOut: zoom(by: 1 / 1.5)
    case .tallerTracks: zoomTracksVertically(by: 1.25)
    case .shorterTracks: zoomTracksVertically(by: 0.8)
    case .pointer: tool = .pointer
    case .pencil: tool = .pencil
    case .scissors: tool = .scissors
    case .glue: tool = .glue
    case .fade: tool = .fade
    case .eraser: tool = .eraser
    case .muteTool: tool = .mute
    case .selectAll: selectAllRegions()
    case .duplicateTrack:
      guard canDuplicateSelectedTrack else { throw AgentError.notPossible("Select a single track to duplicate.") }
      duplicateSelectedTrack()
    case .splitAtPlayhead:
      let before = project
      splitAtPlayhead()
      guard project != before else { throw AgentError.notPossible("Place the playhead inside a selected clip.") }
    case .joinSelection, .packTakes:
      guard selectedRegionIDs.count > 1 else { throw AgentError.notPossible("Select at least two regions.") }
      if action == .joinSelection { joinSelectedRegions() } else { packTakeFolder() }
    case .repeatSelection, .convertLoops:
      guard !selectedRegionIDs.isEmpty else { throw AgentError.notPossible("Select regions first.") }
      if action == .repeatSelection { repeatSelection() } else { convertLoopsToRegions() }
    case .summingStack: createSummingStack()
    case .folderStack: createStack(folder: true)
    case .flattenStack:
      guard let id = selectedStackID else { throw AgentError.notPossible("Select a stack first.") }
      flattenStack(id)
    case .toggleTrackVisibility: toggleSelectedTracksHidden()
    case .showHiddenTracks: showsHiddenTracks = true
    case .freeze, .unfreeze:
      guard canFreezeSelectedTracks, selectedTracksAreFrozen == (action == .unfreeze) else {
        throw AgentError.notPossible("Select tracks eligible for this freeze operation.")
      }
      toggleFreezeSelectedTracks()
      let tasks = selectedTrackIDs.compactMap { freezeTasks[$0] }
      for task in tasks { await task.value }
    case .detectTempo, .adaptTempo, .matchTempo, .correctPitch, .resetPitch, .clearFlexMarkers:
      guard let region = stemSplitTarget else { throw AgentError.notPossible("Select one audio region.") }
      switch action {
      case .correctPitch: correctPitch(of: region.id)
      case .resetPitch: resetPitchEdits(in: [region.id])
      case .clearFlexMarkers: clearFlexMarkers(in: [region.id])
      default:
        detectTempo(of: region.id)
        while tempoDetectionRegionIDs.contains(region.id) { try await Task.sleep(for: .milliseconds(100)) }
        guard project.region(withID: region.id) == region, detectedTempos[region.id] != nil else {
          throw AgentError.notPossible("The selected audio changed or no steady tempo was found.")
        }
        if action == .adaptTempo { adaptProjectTempo(to: region.id) }
        if action == .matchTempo { matchProjectTempo(region.id) }
      }
    }
    if let errorMessage { throw AgentError.notPossible(errorMessage) }
  }

  func splitRecording(_ regionID: Region.ID?, muteVocals: Bool, sixStems: Bool = false) async throws -> [Track] {
    let host = producerHost ?? self
    guard stemSplit == nil, host.stemSplit == nil else { throw AgentError.notPossible("A stem split is already in progress.") }
    let target: Region?
    if let regionID {
      target = project.region(withID: regionID)
    } else if selectedRegionIDs.isEmpty {
      let audio = project.tracks.flatMap(\.regions).filter { if case .audio = $0.content { true } else { false } }
      target = audio.count == 1 ? audio.first : nil
    } else {
      target = stemSplitTarget
    }
    guard let target, case .audio = target.content else { throw AgentError.notPossible("Select one audio region to split.") }
    if producerHost == nil { engine.stop() }
    let dialog = makeStemSplitModel(regionID: target.id)
    dialog.muteVocals = muteVocals
    dialog.sixStems = sixStems
    stemSplit = dialog
    host.stemSplit = dialog
    defer {
      if stemSplit === dialog { stemSplit = nil }
      if host.stemSplit === dialog { host.stemSplit = nil }
    }
    guard let task = startStemSplit() else { throw AgentError.notPossible("The source recording is unavailable.") }
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    if task.isCancelled { throw CancellationError() }
    if dialog.createdTracks.isEmpty {
      throw AgentError.notPossible(errorMessage ?? "The stem split was interrupted.")
    }
    return dialog.createdTracks
  }
}
