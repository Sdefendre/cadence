import Foundation
import CadenceCore

/// Shortcuts and AI proposals share the same validated command dispatcher.
struct ProducerCommand: Equatable {
  let name: String
  var arguments: [String: AgentValue] = [:]
  var reply: String?

  var title: String { AgentToolbox.tool(named: name)?.title ?? name }

  static func parse(_ request: String, in window: ProjectWindowModel) throws -> ProducerCommand? {
    if request.hasPrefix("/") {
      let parts = request.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
      guard let first = parts.first, let tool = AgentToolbox.tool(named: String(first)) else {
        throw AgentError.notPossible("Choose a command from the tools menu.")
      }
      let json = parts.count == 2 ? String(parts[1]) : "{}"
      guard let args = try? JSONDecoder().decode([String: AgentValue].self, from: Data(json.utf8)) else {
        throw AgentError.notPossible("Check the command’s JSON arguments.")
      }
      return ProducerCommand(name: tool.name, arguments: args)
    }
    let text = request.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".! "))
    switch text {
    case "play", "start playback": return ProducerCommand(name: "play", reply: "Playing from the playhead.")
    case "stop", "pause", "stop playback": return ProducerCommand(name: "stop", reply: "Playback stopped.")
    case "undo", "undo that": return ProducerCommand(name: "undo")
    case "redo": return ProducerCommand(name: "redo")
    case "save", "save project": return ProducerCommand(name: "save", reply: "Project saved.")
    case "go to start", "go to beginning", "rewind": return studio(.beginning, "Moved to the start.")
    case "import audio", "attach audio": return studio(.importAudio, "Choose a recording to import.")
    case "split into stems", "split stems", "split the selected clip into stems":
      return ProducerCommand(name: "split_stems", reply: "Separated drums, bass, vocals and other instruments. The original clip is muted.")
    case "split into stems and mute vocals", "split and mute vocals", "split into stems and mute the vocals":
      return ProducerCommand(name: "split_stems", arguments: ["muteVocals": true],
                             reply: "Separated four stems and muted the vocals and original clip.")
    case "split at playhead", "cut at playhead": return studio(.splitAtPlayhead, "Split at the playhead.")
    case "zoom in": return studio(.zoomIn, "Zoomed in.")
    case "zoom out": return studio(.zoomOut, "Zoomed out.")
    default: break
    }
    for panel in StudioPanel.allCases {
      let label = panel.label.lowercased()
      for verb in ["show", "open", "hide", "close"] where
        text == "\(verb) \(label)" || text == "\(verb) the \(label)" {
        let visible = verb == "show" || verb == "open"
        return ProducerCommand(name: "set_panel", arguments: ["panel": .string(panel.rawValue), "visible": .bool(visible)],
                               reply: "\(visible ? "Opened" : "Hid") the \(label).")
      }
    }
    let words = text.split(separator: " ").map(String.init)
    if words.last == "bpm", words.count >= 2, let tempo = Double(words[words.count - 2]),
       ["", "tempo", "set tempo to", "set the tempo to"].contains(words.dropLast(2).joined(separator: " ")) {
      return ProducerCommand(name: "set_tempo", arguments: ["bpm": .double(tempo)], reply: "Set the tempo to \(tempo.formatted()) BPM.")
    }
    if let verb = words.first, ["mute", "unmute", "solo", "unsolo"].contains(verb) {
      var target = words.dropFirst()
      if target.first == "the" { target = target.dropFirst() }
      let label = target.joined(separator: " ")
      guard !label.isEmpty else { return nil }
      let exact = window.project.tracks.filter { $0.name.lowercased() == label }
      var matches = exact
      if matches.isEmpty, ["vocals", "drums", "other", "bass"].contains(label) {
        matches = window.project.tracks.filter { $0.kind == .audio && $0.name.lowercased().hasSuffix(" " + label) }
      }
      if label == "selected track" { matches = window.selectedTrack.map { [$0] } ?? [] }
      if matches.count > 1 { throw AgentError.notPossible("Several tracks match. Select one and ask for the selected track.") }
      guard let track = matches.first else { return nil }
      let flag = verb.hasSuffix("solo") ? "solo" : "mute"
      let value = !verb.hasPrefix("un")
      if (flag == "solo" ? track.channel.isSoloed : track.channel.isMuted) == value {
        throw AgentError.notPossible("“\(track.name)” already has \(flag) \(value ? "on" : "off").")
      }
      return ProducerCommand(
        name: "update_track", arguments: ["track": .string(track.id.uuidString), flag: .bool(value)],
        reply: "\(flag.capitalized) \(value ? "on" : "off") for “\(track.name)”.")
    }
    return nil
  }

  private static func studio(_ action: StudioAction, _ reply: String) -> ProducerCommand {
    ProducerCommand(name: "studio_action", arguments: ["action": .string(action.rawValue)], reply: reply)
  }
}

private extension StudioPanel {
  /// `globalTracks` is a Swift identifier. People naturally type "global tracks".
  var label: String {
    switch self {
    case .globalTracks: "global tracks"
    case .smartControls: "smart controls"
    default: rawValue
    }
  }
}
