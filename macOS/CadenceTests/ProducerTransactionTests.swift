import CadenceCore
import CadenceEngine
import Foundation
import Testing
@testable import Cadence

@MainActor
struct ProducerTransactionTests {
  private let tempo = ProducerCommand(name: "set_tempo", arguments: ["bpm": 103])
  private let add = ProducerCommand(name: "create_track", arguments: ["kind": "audio", "name": "Overdub"])

  private func apply(_ commands: [ProducerCommand], to window: ProjectWindowModel) async throws {
    let assistant = window.assistant
    assistant.pending = .init(snapshot: .init(window), commands: commands)
    assistant.apply(in: window)
    while assistant.isResponding { try await Task.sleep(for: .milliseconds(10)) }
  }

  @Test func laterFailureDoesNotLeaveAnEarlierEditOrAnUndoStep() async throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    let initial = window.project
    let undo = UndoManager()
    window.undoManager = undo
    let missing = ProducerCommand(name: "update_track", arguments: ["track": "absent-sentinel", "mute": true])
    try await apply([tempo, missing], to: window)
    #expect(window.assistant.messages.last?.role == .problem)
    #expect(window.assistant.messages.last?.text.contains("absent-sentinel") == true)
    #expect(window.assistant.messages.last?.actions.isEmpty == true)
    #expect(window.project == initial)
    #expect(!undo.canUndo)
  }

  @Test func editsSeeEarlierStepsAndUndoAndRedoTogether() async throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    let initial = window.project
    let undo = UndoManager()
    undo.groupsByEvent = false
    window.undoManager = undo
    let mute = ProducerCommand(name: "update_track", arguments: ["track": "Overdub", "mute": true])
    undo.beginUndoGrouping()
    try await apply([tempo, add, mute], to: window)
    undo.endUndoGrouping()
    try #require(window.assistant.messages.last?.role == .assistant)
    let edited = window.project
    #expect(edited.tempoMap.tempo(at: .zero) == 103)
    #expect(edited.tracks.first?.channel.isMuted == true)
    #expect(undo.undoActionName == "AI Producer Edits")
    undo.undo()
    #expect(window.project == initial)
    #expect(!undo.canUndo)
    undo.redo()
    #expect(window.project == edited)
  }

  @Test func externalEffectsInBatchesAreRejectedBeforeEditing() async throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    for name in ["save", "undo", "bounce", "export_stem", "studio_action", "play"] {
      try await apply([add, ProducerCommand(name: name)], to: window)
      #expect(window.assistant.messages.last?.text.contains("separately") == true)
      #expect(window.project.tracks.isEmpty)
    }
  }

  @Test func aConcurrentEditWinsAndTheDraftCleansUpOnlyItsOwnFiles() throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    let tx = try ProducerTransaction(window)
    let newFile = try tx.draft.document.newRenderedAudioURL()
    try Data([1]).write(to: newFile)
    let realFile = try window.document.newRenderedAudioURL()
    try Data([2]).write(to: realFile)
    defer { try? FileManager.default.removeItem(at: realFile) }
    try tx.draft.performEdit(AddTrack(Track(name: "Proposed", kind: .audio)), named: "Proposed")
    try window.performEdit(AddTrack(Track(name: "Live", kind: .audio)), named: "Live")
    #expect(throws: AgentError.self) { try tx.commit() }
    tx.close()
    #expect(window.project.tracks.map(\.name) == ["Live"])
    #expect(!FileManager.default.fileExists(atPath: newFile.path))
    #expect(FileManager.default.fileExists(atPath: realFile.path))
  }

  @Test func openPluginChangesSeedTheDraftAndSurviveUndo() throws {
    let plugin = PluginReference(componentType: 0, componentSubType: 0, componentManufacturer: 0,
                                 name: "Test insert", state: Data([1]))
    var project = Project()
    project.stereoOutInserts = [plugin]
    let window = ProjectWindowModel(document: CadenceDocument(project: project))
    defer { window.engine.shutDown() }
    let undo = UndoManager()
    undo.groupsByEvent = false
    window.undoManager = undo
    let current = SetPluginState(Data([2]), forPlugin: plugin.id, on: Project.stereoOutID)
    window.document.openPluginStates = { [current] }
    let tx = try ProducerTransaction(window)
    defer { tx.close() }
    #expect(tx.draft.project.stereoOutInserts.first?.state == Data([2]))
    let proposed = SetPluginState(Data([3]), forPlugin: plugin.id, on: Project.stereoOutID)
    try tx.draft.performEdit(proposed, named: "Adjust effect")
    window.document.openPluginStates = { [SetPluginState(Data([4]), forPlugin: plugin.id, on: Project.stereoOutID)] }
    #expect(throws: AgentError.self) { try tx.commit() }
    #expect(window.project == project)
    window.document.openPluginStates = { [current] }
    undo.beginUndoGrouping()
    try tx.commit()
    undo.endUndoGrouping()
    #expect(window.project.stereoOutInserts.first?.state == Data([3]))
    undo.undo()
    #expect(window.project.stereoOutInserts.first?.state == Data([2]))
    #expect(!undo.canUndo)
  }

  @Test func onlyAnExactRetryResolvesAnOnDeviceFailure() {
    var ledger = AssistantModel.DraftFailures()
    let first = "update_track" + AgentValue.object(["track": "One", "mute": true]).jsonString
    let second = "update_track" + AgentValue.object(["track": "Two", "mute": true]).jsonString
    let retry = "update_track" + AgentValue.object(["mute": true, "track": "One"]).jsonString
    ledger.failed(first, reason: "Unresolved")
    ledger.succeeded(second)
    #expect(ledger.remaining == "Unresolved")
    let different = ledger.takeRetry(second)
    let allowed = ledger.takeRetry(retry)
    let repeated = ledger.takeRetry(retry)
    #expect(!different && allowed && !repeated)
    ledger.succeeded(retry)
    #expect(ledger.remaining == nil)
  }

  @Test func cancelledProposalNeverCommits() async throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    let tx = try ProducerTransaction(window)
    defer { tx.close() }
    try tx.draft.performEdit(AddTrack(Track(name: "Proposed", kind: .audio)), named: "Proposed")
    let task = Task { @MainActor in try tx.commit() }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(window.project.tracks.isEmpty)
  }

  @Test func sixStemRequestsAndComparisonsAreAvailableOffline() throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    let split = try #require(try ProducerCommand.parse("Split into six stems and mute vocals", in: window))
    #expect(split.arguments == ["sixStems": true, "muteVocals": true])
    #expect(try ProducerCommand.parse("Split into six stems and add new tracks", in: window) == nil)
    for (text, mode) in [("Original mix", "original"), ("Instrumental", "instrumental"), ("All stems", "allStems")] {
      let command = try #require(try ProducerCommand.parse(text, in: window))
      #expect(command.name == "compare_stem_mix" && command.arguments["mode"] == .string(mode))
    }
  }
}
