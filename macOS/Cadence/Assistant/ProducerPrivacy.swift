//
//  ProducerPrivacy.swift
//  Cadence
//

import CadenceCore
import Foundation

/// Removes personal project metadata before it is sent to a provider. The producer keeps
/// short item IDs, positions, kinds and controls, so a proposal can still target the open
/// song without learning its title, recording names, paths or sound-library metadata.
enum ProducerPrivacy {
  struct Summary {
    let value: AgentValue
    /// Existing-track aliases resolve to the stable local ID, rather than a name. This
    /// avoids ambiguity for duplicated recording names and makes provider commands
    /// deterministic without exposing the local name.
    fileprivate let aliasesToTrackReferences: [String: String]

    func restore(_ response: (reply: String, commands: [ProducerCommand])) -> (reply: String, commands: [ProducerCommand]) {
      (response.reply, response.commands.map { command in
        var command = command
        for key in ["track", "tracks"] {
          guard let value = command.arguments[key] else { continue }
          command.arguments[key] = restoreTrackReferences(value)
        }
        return command
      })
    }

    private func restoreTrackReferences(_ value: AgentValue) -> AgentValue {
      switch value {
      case .string(let alias): .string(aliasesToTrackReferences[alias.lowercased()] ?? alias)
      case .array(let aliases): .array(aliases.map(restoreTrackReferences))
      default: value
      }
    }
  }

  static func summary(_ value: AgentValue) -> AgentValue { makeSummary(value).value }

  static func makeSummary(_ value: AgentValue) -> Summary {
    var aliases = Aliases()
    let value = clean(value, aliases: &aliases, location: .root)
    return Summary(value: value, aliasesToTrackReferences: aliases.trackReferencesByAlias)
  }

  private enum Location: Equatable {
    case root, track, region, section, marker, workspace, other
  }

  private struct Aliases {
    var tracks: [String: String] = [:]
    var tracksByID: [String: String] = [:]
    var trackReferencesByAlias: [String: String] = [:]
    var trackCounts: [String: Int] = [:]
    var regionCount = 0
    var sectionCount = 0
    var markerCount = 0

    mutating func track(for object: [String: AgentValue]) -> String {
      let kind = object["kind"]?.stringValue ?? "track"
      let rawName = object["name"]?.stringValue ?? ""
      let role = kind == "audio" ? stemRole(in: rawName) : nil
      let alias: String
      if let role {
        let prefix = "\(role) stem"
        trackCounts[prefix, default: 0] += 1
        alias = trackCounts[prefix] == 1 ? prefix : "\(prefix) \(trackCounts[prefix]!)"
      } else if kind == "aux", rawName.localizedCaseInsensitiveContains("stem") {
        let prefix = "Stem folder"
        trackCounts[prefix, default: 0] += 1
        alias = trackCounts[prefix] == 1 ? prefix : "\(prefix) \(trackCounts[prefix]!)"
      } else {
        let prefix: String = switch kind {
        case "audio": "Audio track"
        case "aux": "Aux track"
        case "instrument": "Instrument track"
        default: "Track"
        }
        trackCounts[prefix, default: 0] += 1
        alias = "\(prefix) \(trackCounts[prefix]!)"
      }
      // Prefer stable IDs. For name-only summaries an ambiguous selection must
      // never point to a different track just because it came first.
      if let id = object["id"]?.stringValue { tracksByID[id] = alias }
      tracks[rawName] = tracks[rawName] == nil ? alias : "Selected track"
      trackReferencesByAlias[alias.lowercased()] = object["id"]?.stringValue ?? rawName
      return alias
    }

    private func stemRole(in name: String) -> String? {
      let lowered = name.lowercased()
      return ["Vocals", "Drums", "Bass", "Guitar", "Piano", "Other"].first {
        lowered == $0.lowercased() || lowered.hasSuffix(" " + $0.lowercased())
      }
    }
  }

  private static func clean(_ value: AgentValue, aliases: inout Aliases, location: Location) -> AgentValue {
    switch value {
    case .array(let values):
      return .array(values.map { clean($0, aliases: &aliases, location: location) })
    case .object(let object):
      return clean(object, aliases: &aliases, location: location)
    default:
      return value
    }
  }

  private static func clean(_ object: [String: AgentValue], aliases: inout Aliases, location: Location) -> AgentValue {
    let resolvedLocation: Location
    if object["kind"] != nil, object["regions"] != nil { resolvedLocation = .track }
    else if object["type"] != nil, object["start"] != nil, object["end"] != nil { resolvedLocation = .region }
    else if object["bars"] != nil, object["start"] != nil, object["end"] != nil { resolvedLocation = .section }
    else { resolvedLocation = location }

    var result: [String: AgentValue] = [:]
    let trackAlias = resolvedLocation == .track ? aliases.track(for: object) : nil
    // Swift dictionaries do not promise key order. Resolve track aliases before
    // workspace.selectedTracks so the provider sees stable aliases every time.
    if location == .root, let tracks = object["tracks"] {
      result["tracks"] = clean(tracks, aliases: &aliases, location: .root)
    }
    for (key, value) in object {
      if key == "tracks", result[key] != nil { continue }
      switch key {
      case "path", "url", "file", "fileName", "filename", "library", "libraryName", "artist", "creator":
        result[key] = .string("Private local metadata")
      case "instrument":
        result[key] = .string("Configured instrument")
      case "name", "title":
        switch resolvedLocation {
        case .root:
          result[key] = .string("Current project")
        case .track:
          result[key] = .string(trackAlias ?? "Track")
        case .region:
          aliases.regionCount += 1
          result[key] = .string("Audio region \(aliases.regionCount)")
        case .section:
          aliases.sectionCount += 1
          result[key] = .string("Section \(aliases.sectionCount)")
        case .marker:
          aliases.markerCount += 1
          result[key] = .string("Marker \(aliases.markerCount)")
        default:
          result[key] = .string("Private item")
        }
      case "selectedTracks":
        let names = value.arrayValue ?? []
        if let ids = object["selectedTrackIDs"]?.arrayValue, ids.count == names.count {
          result[key] = .array(ids.map { .string(aliases.tracksByID[$0.stringValue ?? ""] ?? "Selected track") })
          continue
        }
        result[key] = .array(names.map { entry in
          guard let name = entry.stringValue else { return clean(entry, aliases: &aliases, location: .workspace) }
          return .string(aliases.tracks[name] ?? "Selected track")
        })
      case "markers":
        result[key] = clean(value, aliases: &aliases, location: .marker)
      case "sections":
        result[key] = clean(value, aliases: &aliases, location: .section)
      default:
        result[key] = clean(value, aliases: &aliases, location: resolvedLocation)
      }
    }
    return .object(result)
  }
}
