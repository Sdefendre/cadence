import Foundation
import Testing
import CadenceCore

@testable import Cadence

struct ProducerPrivacyTests {
  private let recording = "Unreleased Demo Private Recording"
  private let project = "Late Night Project"
  private let path = "/Users/example_artist/Downloads/Unreleased Demo Private Recording.mp3"
  private let library = "Private Samples Library"

  private var song: AgentValue {
    [
      "name": .string(project),
      "tracks": [
        ["id": "aaaabbbb", "number": 1, "name": .string(recording), "kind": "audio", "regions": 1,
         "instrument": .string("Sampler (\(library)/\(path))"), "path": .string(path)],
        ["id": "ccccdddd", "number": 2, "name": .string("\(recording) Vocals"), "kind": "audio", "regions": 1],
        ["id": "eeeeffff", "number": 3, "name": "Personal Piano", "kind": "instrument", "regions": 2,
         "instrument": .string("\(library)/SecretPreset.aupreset")]
      ],
      "workspace": ["selectedTracks": [.string(recording), .string("\(recording) Vocals")], "selectedRegions": ["01234567"]],
      "sections": [["id": "section1", "name": "Private Intro", "start": "1:1", "end": "9:1", "bars": 8]],
      "markers": [["id": "marker1", "name": "Private Marker", "at": "1:1"]],
    ]
  }

  private func assertPrivate(_ text: String) {
    #expect(!text.contains(recording))
    #expect(!text.contains(project))
    #expect(!text.contains(path))
    #expect(!text.contains(library))
    #expect(!text.contains("example_artist"))
  }

  @Test func summaryUsesNeutralNamesAndStableIDs() {
    let privateSummary = ProducerPrivacy.summary(song)
    let text = privateSummary.jsonString
    assertPrivate(text)
    #expect(text.contains("Current project"))
    #expect(text.contains("Audio track 1"))
    #expect(text.contains("Vocals stem"))
    #expect(text.contains("Instrument track 1"))
    #expect(text.contains("aaaabbbb") && text.contains("ccccdddd") && text.contains("01234567"))
    #expect(privateSummary == ProducerPrivacy.summary(song))
  }

  @Test func allProviderRequestShapesUseThePrivateSummary() throws {
    for provider in [ProducerProvider.qwen, .openRouter, .openAI, .grok] {
      let model = provider == .openRouter ? ProducerProvider.deepSeek1214 : "synthetic-model"
      let connection = ProducerConnection(provider: provider, model: model, key: provider.local ? "" : "synthetic-key")
      let request = try connection.makeRequest(request: "Review the mix", song: song)
      let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
      assertPrivate(body)
      #expect(body.contains("aaaabbbb"))
    }
  }

  @Test func chatGPTPlanningPromptUsesThePrivateSummary() {
    let connection = ProducerConnection(provider: .chatGPT, model: "", key: "")
    let prompt = connection.planningPrompt(request: "Review the mix", song: song)
    assertPrivate(prompt)
    #expect(prompt.contains("Vocals stem") && prompt.contains("ccccdddd"))
  }

  @Test func aliasesAreRestoredForExistingTrackCommands() {
    let sanitized = ProducerPrivacy.makeSummary(song)
    let response = sanitized.restore(("", [
      ProducerCommand(name: "update_track", arguments: ["track": "Audio track 1", "mute": true]),
      ProducerCommand(name: "delete_tracks", arguments: ["tracks": ["Vocals stem", "Instrument track 1"]]),
      ProducerCommand(name: "create_track", arguments: ["name": "Audio track 1", "kind": "audio"]),
    ]))
    #expect(response.commands[0].arguments["track"] == "aaaabbbb")
    #expect(response.commands[1].arguments["tracks"] == .array([.string("ccccdddd"), .string("eeeeffff")]))
    #expect(response.commands[2].arguments["name"] == "Audio track 1")
  }

  @Test func duplicateNamesAndRepeatedStemFoldersKeepUniqueAliasesAndIDTargets() {
    let duplicate: AgentValue = [
      "name": "Unreleased Private Project",
      "tracks": [
        ["id": "track-one", "name": "Private Stem Folder", "kind": "aux", "regions": 0],
        ["id": "track-two", "name": "Private Stem Folder", "kind": "aux", "regions": 0],
        ["id": "track-three", "name": "Private Take", "kind": "audio", "regions": 1],
        ["id": "track-four", "name": "Private Take", "kind": "audio", "regions": 1],
      ],
      "workspace": ["selectedTracks": ["Private Stem Folder", "Private Take"], "selectedTrackIDs": ["track-two", "track-four"]],
    ]

    let summary = ProducerPrivacy.makeSummary(duplicate)
    #expect(summary.value["workspace"]?["selectedTracks"] == ["Stem folder 2", "Audio track 2"])
    let text = summary.value.jsonString
    #expect(!text.contains("Unreleased Private Project") && !text.contains("Private Stem Folder") && !text.contains("Private Take"))
    #expect(text.contains("Stem folder") && text.contains("Stem folder 2"))
    #expect(text.contains("Audio track 1") && text.contains("Audio track 2"))

    let response = summary.restore(("", [
      ProducerCommand(name: "update_track", arguments: ["track": "Stem folder 2"]),
      ProducerCommand(name: "delete_tracks", arguments: ["tracks": ["Audio track 1", "Audio track 2"]]),
    ]))
    #expect(response.commands[0].arguments["track"] == "track-two")
    #expect(response.commands[1].arguments["tracks"] == .array([.string("track-three"), .string("track-four")]))
  }

  @Test func existingNamesCannotBeShadowedByAliases() {
    let song: AgentValue = [
      "tracks": [
        ["id": "first-id", "name": "Private take", "kind": "audio", "regions": 1],
        ["id": "second-id", "name": "Audio Track 1", "kind": "audio", "regions": 0],
      ],
      "sections": [["id": "intro-id", "name": "Section 1", "start": "1", "end": "4", "bars": 3]]
    ]
    let summary = ProducerPrivacy.makeSummary(song)
    let commands = summary.restore(("", [
      ProducerCommand(name: "update_track", arguments: ["track": "Audio track 1", "mute": true]),
      ProducerCommand(name: "update_track", arguments: ["track": "Audio track 2", "mute": true]),
      ProducerCommand(name: "set_chords", arguments: ["section": "Section 1"]),
    ])).commands
    #expect(commands[0].arguments["track"] == "Audio track 1")
    #expect(commands[1].arguments["track"] == "first-id")
    #expect(commands[2].arguments["section"] == "Section 1")
  }

  @Test func earlierEditsCanIntroduceRealNamesThatMatchPrivateAliases() {
    let summary = ProducerPrivacy.makeSummary(song)
    let edits = summary.restore(("", [
      ProducerCommand(name: "create_track", arguments: ["kind": "audio", "name": "Audio track 1"]),
      ProducerCommand(name: "update_track", arguments: ["track": "Audio track 1", "mute": true]),
      ProducerCommand(name: "update_track", arguments: ["track": "Vocals stem", "name": "Instrument track 1"]),
      ProducerCommand(name: "select_items", arguments: ["tracks": ["Instrument track 1", "Audio track 1"]]),
      ProducerCommand(name: "set_arrangement", arguments: ["sections": [["name": "Section 1", "bars": 4]]]),
      ProducerCommand(name: "set_chords", arguments: ["section": "Section 1"]),
    ])).commands
    #expect(edits[1].arguments["track"] == "Audio track 1")
    #expect(edits[2].arguments["track"] == "ccccdddd")
    #expect(edits[3].arguments["tracks"] == ["Instrument track 1", "Audio track 1"])
    #expect(edits[5].arguments["section"] == "Section 1")
  }

  @Test func restoresExistingTrackAndSectionReferencesWithoutChangingNewNames() {
    let project: AgentValue = [
      "name": "Demo",
      "tracks": [
        ["id": "audio-id", "name": "Lead", "kind": "audio", "regions": 1, "output": "Delay"],
        ["id": "aux-id", "name": "Delay", "kind": "aux", "regions": 0, "output": "Lead",
         "sends": [["to": "Lead", "levelDb": -8]]],
      ],
      "sections": [
        ["id": "verse-id", "name": "Verse", "start": "1:1", "end": "9:1", "bars": 8],
        ["id": "chorus-id", "name": "Chorus", "start": "9:1", "end": "17:1", "bars": 8],
      ],
    ]
    let summary = ProducerPrivacy.makeSummary(project)
    #expect(summary.value.jsonString.contains("Aux track 1") && !summary.value.jsonString.contains("Lead") && !summary.value.jsonString.contains("Delay"))
    let response = summary.restore(("", [
      ProducerCommand(name: "set_send", arguments: ["track": "Audio track 1", "aux": "Aux track 1"]),
      ProducerCommand(name: "add_automation", arguments: ["track": "Audio track 1", "parameter": "send:Aux track 1"]),
      ProducerCommand(name: "set_chords", arguments: ["section": "Section 2", "bars": ["C", "G"]]),
      ProducerCommand(name: "add_session_player", arguments: ["track": "Audio track 1", "sections": ["Section 1", "Section 2"]]),
      ProducerCommand(name: "create_track", arguments: ["name": "Audio track 1", "kind": "audio"]),
      ProducerCommand(name: "set_arrangement", arguments: ["sections": [["name": "Section 1", "bars": 8]]]),
    ]))

    #expect(response.commands[0].arguments["track"] == "audio-id")
    #expect(response.commands[0].arguments["aux"] == "aux-id")
    #expect(response.commands[1].arguments["parameter"] == "send:aux-id")
    #expect(response.commands[2].arguments["section"] == "chorus-id")
    #expect(response.commands[3].arguments["track"] == "audio-id")
    #expect(response.commands[3].arguments["sections"] == .array([.string("verse-id"), .string("chorus-id")]))
    #expect(response.commands[4].arguments["name"] == "Audio track 1")
    #expect(response.commands[5].arguments["sections"] == .array([.object(["name": .string("Section 1"), "bars": .int(8)])]))
  }
}
