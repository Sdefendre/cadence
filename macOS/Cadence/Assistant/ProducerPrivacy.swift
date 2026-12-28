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
    fileprivate let aliasesToSectionReferences: [String: String]
    fileprivate let aliasesToRegionReferences: [String: String]

    func restore(_ response: (reply: String, commands: [ProducerCommand])) -> (reply: String, commands: [ProducerCommand]) {
      var tracks = aliasesToTrackReferences
      var sections = aliasesToSectionReferences
      var regions = aliasesToRegionReferences
      return (response.reply, response.commands.map { command in
        var command = command
        for key in ["track", "tracks", "aux", "output"] {
          if let value = command.arguments[key] {
            command.arguments[key] = restoreReferences(value, from: tracks)
          }
        }
        for key in sectionReferenceKeys(for: command.name) {
          if let value = command.arguments[key] {
            command.arguments[key] = restoreReferences(value, from: sections)
          }
        }
        for key in ["region", "regions"] {
          if let value = command.arguments[key] {
            command.arguments[key] = restoreReferences(value, from: regions)
          }
        }
        if ["add_automation", "clear_automation"].contains(command.name),
           case .string(let parameter)? = command.arguments["parameter"] {
          let pieces = parameter.split(separator: ":", maxSplits: 1)
          if pieces.count == 2, pieces[0].trimmingCharacters(in: .whitespaces).lowercased() == "send" {
            let alias = String(pieces[1]).trimmingCharacters(in: .whitespaces)
            if let reference = tracks[alias.lowercased()] {
              command.arguments["parameter"] = .string("send:\(reference)")
            }
          }
        }
        // Resolve this command against the pre-edit names first. A name introduced
        // here takes precedence over its former alias in every subsequent command.
        if let name = command.arguments["name"]?.stringValue {
          let key = ProducerPrivacy.normalized(name)
          switch command.name {
          case "create_track", "update_track": tracks[key] = nil
          case "create_region", "edit_region": regions[key] = nil
          default: break
          }
        }
        if command.name == "set_arrangement" { sections.removeAll() }
        return command
      })
    }

    private func restoreReferences(_ value: AgentValue, from aliases: [String: String]) -> AgentValue {
      switch value {
      case .string(let alias): .string(aliases[alias.lowercased()] ?? alias)
      case .array(let values): .array(values.map { restoreReferences($0, from: aliases) })
      default: value
      }
    }

    /// These tools accept existing arrangement sections. `set_arrangement.sections`
    /// deliberately is not listed: those are new names chosen by the model.
    private func sectionReferenceKeys(for command: String) -> [String] {
      switch command {
      case "set_chords": return ["section"]
      case "add_drummer", "add_session_player", "edit_session_part": return ["sections"]
      default: return []
      }
    }
  }

  static func summary(_ value: AgentValue) -> AgentValue { makeSummary(value).value }

  static func makeSummary(_ value: AgentValue) -> Summary {
    // A typed name must never be rewritten as the ID of some other item.
    var aliases = Aliases(reserved: localNames(in: value))
    let value = clean(value, aliases: &aliases, location: .root)
    return Summary(
      value: value,
      aliasesToTrackReferences: aliases.trackReferencesByAlias,
      aliasesToSectionReferences: aliases.sectionReferencesByAlias,
      aliasesToRegionReferences: aliases.regionReferencesByAlias
    )
  }

  private static func localNames(in value: AgentValue) -> Set<String> {
    switch value {
    case .array(let items): return items.reduce(into: []) { $0.formUnion(localNames(in: $1)) }
    case .object(let object):
      var names = Set<String>()
      for (key, item) in object {
        if key == "name", let name = item.stringValue { names.insert(normalized(name)) }
        names.formUnion(localNames(in: item))
      }
      return names
    default: return []
    }
  }

  private static func normalized(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
  }

  private enum Location: Equatable {
    case root, track, region, section, marker, workspace, other
  }

  private struct Aliases {
    var tracks: [String: String] = [:]
    var tracksByID: [String: String] = [:]
    var trackReferencesByAlias: [String: String] = [:]
    var sectionReferencesByAlias: [String: String] = [:]
    var regionReferencesByAlias: [String: String] = [:]
    var reserved: Set<String>
    var counts: [String: Int] = [:]
    var markerCount = 0

    mutating func next(_ prefix: String, numbered: Bool = true) -> String {
      while true {
        let index = counts[prefix, default: 0] + 1
        counts[prefix] = index
        let candidate = !numbered && index == 1 ? prefix : "\(prefix) \(index)"
        if reserved.insert(normalized(candidate)).inserted { return candidate }
      }
    }

    mutating func track(for object: [String: AgentValue]) -> String {
      let kind = object["kind"]?.stringValue ?? "track"
      let rawName = object["name"]?.stringValue ?? ""
      let alias: String
      if kind == "audio", let role = stemRole(in: rawName) {
        alias = next("\(role) stem", numbered: false)
      } else if kind == "aux", rawName.localizedCaseInsensitiveContains("stem") {
        alias = next("Stem folder", numbered: false)
      } else {
        let prefix: String = switch kind {
        case "audio": "Audio track"
        case "aux": "Aux track"
        case "instrument": "Instrument track"
        default: "Track"
        }
        alias = next(prefix)
      }
      // Prefer stable IDs. For name-only summaries an ambiguous selection must
      // never point to a different track just because it came first.
      if let id = object["id"]?.stringValue { tracksByID[id] = alias }
      tracks[rawName] = tracks[rawName] == nil ? alias : "Selected track"
      trackReferencesByAlias[alias.lowercased()] = object["id"]?.stringValue ?? rawName
      return alias
    }

    func trackAlias(for reference: String) -> String? {
      tracksByID[reference] ?? tracks[reference]
    }

    mutating func section(for object: [String: AgentValue]) -> String {
      let alias = next("Section")
      sectionReferencesByAlias[alias.lowercased()] = object["id"]?.stringValue ?? alias
      return alias
    }

    mutating func region(for object: [String: AgentValue]) -> String {
      let alias = next("Audio region")
      regionReferencesByAlias[alias.lowercased()] = object["id"]?.stringValue ?? alias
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
    else { resolvedLocation = location == .track || location == .region || location == .section ? .other : location }

    var result: [String: AgentValue] = [:]
    let trackAlias = resolvedLocation == .track ? aliases.track(for: object) : nil
    let sectionAlias = resolvedLocation == .section ? aliases.section(for: object) : nil
    let regionAlias = resolvedLocation == .region ? aliases.region(for: object) : nil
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
          result[key] = .string(regionAlias ?? "Audio region")
        case .section:
          result[key] = .string(sectionAlias ?? "Section")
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
      case "output", "to":
        if let reference = value.stringValue {
          result[key] = .string(aliases.trackAlias(for: reference) ?? "Routing destination")
        } else {
          result[key] = clean(value, aliases: &aliases, location: resolvedLocation)
        }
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
