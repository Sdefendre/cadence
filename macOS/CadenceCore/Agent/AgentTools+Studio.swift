import Foundation

/// Actions that require a live workstation rather than a headless project editor.
@MainActor
public protocol StudioSession: AgentSession {
  func searchLocalMusic(_ query: String) async throws -> AgentValue
  func importLocalMusic(_ id: String) async throws -> AgentValue
  func searchPublicAudio(_ query: String) async throws -> AgentValue
  func importPublicAudio(_ id: String) async throws -> AgentValue
  var workspaceState: AgentValue { get }
  func setPanel(_ panel: StudioPanel, visible: Bool)
  func selectTracks(_ tracks: [Track.ID], regions: [Region.ID])
  func seek(to position: Tick)
  func runStudioAction(_ action: StudioAction) async throws
  func splitRecording(_ regionID: Region.ID?, muteVocals: Bool, sixStems: Bool) async throws -> [Track]
  func compareStemMix(_ mode: StemMixMode) throws
  func requestStemExport(_ trackID: Track.ID) async throws -> Bool
}

public enum StudioPanel: String, CaseIterable, Sendable {
  case mixer, editor, inspector, library, loops, automation, globalTracks, smartControls
}

/// One source for the command palette, model schemas and application dispatch.
public enum StudioAction: String, CaseIterable, Sendable {
  case importAudio, importMIDI, exportTracks, exportMIDI, exportDAWProject, exportScorePDF, exportMusicXML
  case bounceInPlace, stripSilence, mastering, saveTemplate
  case record, stopRecording, capturePerformance, toggleMetronome, toggleCycle, toggleAutopunch, toggleReplace
  case previousMarker, nextMarker, previousBar, nextBar, beginning
  case zoomIn, zoomOut, tallerTracks, shorterTracks
  case pointer, pencil, scissors, glue, fade, eraser, muteTool
  case selectAll, duplicateTrack, splitAtPlayhead, joinSelection, repeatSelection, convertLoops, packTakes
  case summingStack, folderStack, flattenStack, toggleTrackVisibility, showHiddenTracks, freeze, unfreeze
  case detectTempo, matchTempo, adaptTempo, correctPitch, resetPitch, clearFlexMarkers
}

extension AgentToolbox {
  static let audioSourceTools: [AgentTool] = [
    exportStem,
    AgentTool(name: "search_local_music", title: "Find in Music",
              description: "Finds locally available, unprotected recordings in Music by title or artist. Show results before importing.",
              properties: ["query": Schema.string("Title or artist.")], required: ["query"], isReadOnly: true) { args, session in
      try await studio(session).searchLocalMusic(args.string("query"))
    },
    AgentTool(name: "search_public_audio", title: "Search CC0 Audio",
              description: "Searches the web for CC0 or public-domain MP3s. Use only for explicit online searches. Show results before downloading.",
              properties: ["query": Schema.string("Public search terms. No private data.")], required: ["query"], isReadOnly: true) { args, session in
      try await studio(session).searchPublicAudio(args.string("query"))
    },
    AgentTool(name: "import_local_music", title: "Import from Music",
              description: "Adds a local Music result to a new audio track. Use the exact id from search_local_music chosen by the person.",
              properties: ["id": Schema.string("Selected local result id.")], required: ["id"]) { args, session in
      try await studio(session).importLocalMusic(args.string("id"))
    },
    AgentTool(name: "import_public_audio", title: "Download and Import",
              description: "Downloads an explicitly chosen CC0 or public-domain recording to a new track. Use the selected id from search_public_audio.",
              properties: ["id": Schema.string("Selected public result id.")], required: ["id"]) { args, session in
      try await studio(session).importPublicAudio(args.string("id"))
    }
  ]

  static let studioTools: [AgentTool] = [
    workspace, setPanel, selectItems, seek, studioAction, splitStems, compareStemMix, audioEnvelope
  ]

  private static func studio(_ session: any AgentSession) throws -> any StudioSession {
    guard let studio = session as? any StudioSession else {
      throw AgentError.notPossible("Open a Cadence project window to use this control.")
    }
    return studio
  }

  static let workspace = AgentTool(
    name: "get_workspace", title: "Inspect Workspace",
    description: "Reads selected tracks and regions, open panels, recording state and the current arrange tool.",
    isReadOnly: true
  ) { _, session in
    try studio(session).workspaceState
  }

  static let setPanel = AgentTool(
    name: "set_panel", title: "Show or Hide Panel",
    description: "Shows or hides the mixer, editor, inspector, library, loops, automation, global tracks or smart controls.",
    properties: [
      "panel": Schema.choice(StudioPanel.allCases.map(\.rawValue), "Which panel to control."),
      "visible": Schema.boolean("True to show. False to hide.")
    ], required: ["panel", "visible"]
  ) { args, session in
    let window = try studio(session)
    window.setPanel(try args.choice("panel", StudioPanel.self), visible: try args.bool("visible"))
    return window.workspaceState
  }

  static let selectItems = AgentTool(
    name: "select_items", title: "Select Tracks or Regions",
    description: "Selects tracks or regions for the next action. Region selection also selects their tracks.",
    properties: [
      "tracks": Schema.array(Schema.track, "Track numbers, names or ids."),
      "regions": Schema.array(Schema.region, "Region ids from get_track.")
    ]
  ) { args, session in
    let window = try studio(session)
    let project = session.project
    var tracks = try (args.optionalArray("tracks") ?? []).map { try AgentNames.track($0, in: project).id }
    let regions = try args.has("regions") ? args.regions("regions", in: project) : []
    tracks += regions.compactMap { AgentNames.track(containing: $0.id, in: project)?.id }
    guard !tracks.isEmpty else { throw AgentError.notPossible("Choose tracks or regions to select.") }
    window.selectTracks(tracks, regions: regions.map(\.id))
    return window.workspaceState
  }

  static let seek = AgentTool(
    name: "seek", title: "Move Playhead",
    description: "Moves the playhead without starting playback. Give one musical position or time in seconds.",
    properties: ["at": Schema.position("Bar or bar:beat."), "seconds": Schema.number("Time from the start in seconds.")]
  ) { args, session in
    let map = session.project.tempoMap
    let position: Tick
    if let seconds = try args.optionalDouble("seconds") {
      guard !args.has("at"), (0...map.seconds(at: session.project.endPosition)).contains(seconds) else {
        throw AgentError.invalidArgument("seconds", "Give one time within the project.")
      }
      position = map.tickPosition(atSeconds: seconds)
    } else {
      position = try args.position("at", in: session.project)
    }
    guard position >= .zero, position <= session.project.endPosition else {
      throw AgentError.invalidArgument("at", "Choose a position within the project.")
    }
    try studio(session).seek(to: position)
    return ["playhead": AgentNotation.format(position, tempoMap: map)]
  }

  static let studioAction = AgentTool(
    name: "studio_action", title: "Studio Command",
    description: "Runs an editor, transport, recording, stack, Flex, import or export command on the current selection. File dialogs require the user to choose a file.",
    properties: ["action": Schema.choice(StudioAction.allCases.map(\.rawValue), "The command to run.")],
    required: ["action"]
  ) { args, session in
    let action = try args.choice("action", StudioAction.self)
    let window = try studio(session)
    try await window.runStudioAction(action)
    return ["command": .string(action.rawValue), "workspace": window.workspaceState]
  }

  static let splitStems = AgentTool(
    name: "split_stems", title: "Split into Stems",
    description: "Split one recording locally into drums, bass, other and vocals. Mutes the original. For six stems set sixStems to true.",
    properties: [
      "region": Schema.region,
      "muteVocals": Schema.boolean("Mute the new vocal channel, leaving it editable."),
      "sixStems": Schema.boolean("Separate guitar and piano too. Defaults to false for a four-stem split.")
    ]
  ) { args, session in
    let region = try args.has("region") ? args.region("region", in: session.project).id : nil
    let tracks = try await studio(session).splitRecording(
      region, muteVocals: args.has("muteVocals") ? args.bool("muteVocals") : false,
      sixStems: args.has("sixStems") ? args.bool("sixStems") : false)
    return ["stems": .array(tracks.map { AgentDescriptions.track($0, in: session.project) })]
  }

  static let compareStemMix = AgentTool(
    name: "compare_stem_mix", title: "Compare Stem Mix",
    description: "Switch an existing split to the original recording, instrumental (no vocals) or all stems, without separating again or moving faders.",
    properties: ["mode": Schema.choice(StemMixMode.allCases.map(\.rawValue), "Mix to hear.")], required: ["mode"]
  ) { args, session in
    let mode = try args.choice("mode", StemMixMode.self)
    try studio(session).compareStemMix(mode)
    return ["mode": .string(mode.rawValue)]
  }

  static let exportStem = AgentTool(
    name: "export_stem", title: "Export Stem WAV",
    description: "Open the Save dialog for one separated track’s original WAV, even when muted. Request separately. Only the user chooses a destination.",
    properties: ["track": Schema.track], required: ["track"]
  ) { args, session in
    let track = try args.track("track", in: session.project)
    let saved = try await studio(session).requestStemExport(track.id)
    return ["saved": .bool(saved)]
  }

  static let audioEnvelope = AgentTool(
    name: "audio_envelope", title: "Edit Gain and Fades",
    description: "Adjusts audio clip gain and fade lengths on one or more regions in a single undo step.",
    properties: [
      "regions": Schema.array(Schema.region, "Audio region ids."),
      "gainDb": Schema.number("Gain in dB, −96 through +30."),
      "fadeIn": Schema.number("Fade-in length in seconds."),
      "fadeOut": Schema.number("Fade-out length in seconds.")
    ], required: ["regions"]
  ) { args, session in
    let regions = try args.regions("regions", in: session.project)
    let ids = Set(regions.map(\.id))
    let gain = try args.optionalDouble("gainDb")
    let fadeIn = try args.optionalDouble("fadeIn")
    let fadeOut = try args.optionalDouble("fadeOut")
    guard gain != nil || fadeIn != nil || fadeOut != nil else { throw AgentError.notPossible("Supply a gain or fade length.") }
    if let gain, !RegionParameter.gainRange.contains(gain) { throw AgentError.invalidArgument("gainDb", "Use −96 to +30 dB.") }
    for region in regions {
      guard case .audio(let audio) = region.content else { throw AgentError.notPossible("Select only audio regions.") }
      let start = fadeIn ?? audio.fadeIn
      let end = fadeOut ?? audio.fadeOut
      guard start >= 0, end >= 0, start + end <= session.project.duration(of: region) else {
        throw AgentError.notPossible("The fades must fit inside each clip without overlapping.")
      }
    }
    var parameters: [RegionParameter] = []
    if let gain { parameters.append(.gain(gain)) }
    if fadeIn != nil && fadeOut != nil { parameters.append(.fadeOut(0)) }
    if let fadeIn { parameters.append(.fadeIn(fadeIn)) }
    if let fadeOut { parameters.append(.fadeOut(fadeOut)) }
    let commands = parameters.map { SetRegionParameter($0, for: ids) }
    try session.performEdit(CompositeCommand("Edit Gain and Fades", commands: commands), named: "Edit Gain and Fades")
    return ["updated": .int(ids.count)]
  }
}
