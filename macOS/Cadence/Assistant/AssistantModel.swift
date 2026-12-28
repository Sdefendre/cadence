//
//  AssistantModel.swift
//  Cadence
//

import Foundation
import FoundationModels
import CadenceCore

/// Each window starts with the user's chosen model. Optional external providers return
/// proposals to review against the original project and selection.
///
/// The model's context is small (about 4,096 tokens), so each request is answered in two
/// steps: a tiny request sorts it into an `AgentArea`, then a fresh session answers it with
/// that area's tools, a short guide and a summary of the song.
@MainActor
@Observable
final class AssistantModel {
  struct Message: Identifiable, Equatable {
    enum Role { case person, assistant, problem }
    let id = UUID()
    var role: Role
    var text: String
    /// The tools it used, by title: "Set Tempo", "Add Notes"…
    var actions: [String] = []
  }

  var messages: [Message] = []
  var draft = ""
  private(set) var isResponding = false
  /// The tool running now, to show while it works.
  private(set) var currentAction: String?
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var actions: [String] = []

  /// Why the assistant can't be used on this Mac now, or `nil` when it can.
  var unavailableReason: String? {
    Self.explanation(of: SystemLanguageModel.default.availability)
  }

  static func explanation(of availability: SystemLanguageModel.Availability) -> String? {
    switch availability {
    case .available: nil
    case .unavailable(.appleIntelligenceNotEnabled):
      "Turn on Apple Intelligence in System Settings › Apple Intelligence & Siri to use the Assistant."
    case .unavailable(.deviceNotEligible):
      "The Assistant needs a Mac that supports Apple Intelligence."
    case .unavailable(.modelNotReady):
      "Apple Intelligence is still getting ready on this Mac (it downloads its model in the background). Try again in a while."
    case .unavailable:
      "Apple Intelligence isn’t available on this Mac right now."
    }
  }

  init(defaults: UserDefaults = .standard) {
    let startup = ProducerSelection.load(from: defaults)
    provider = startup.provider
    models = [startup.provider: startup.model]
  }

  var provider: ProducerProvider
  var discovered: [ProducerProvider: [String]] = [:]
  var models: [ProducerProvider: String] = [:]
  var keys: [ProducerProvider: String] = [:]
  var modelName: String {
    get { models[provider] ?? provider.defaultModel }
    set { models[provider] = newValue }
  }
  var selection: ProducerSelection {
    ProducerSelection(provider: provider, model: modelName.trimmingCharacters(in: .whitespacesAndNewlines))
  }
  var apiKey: String {
    get { keys[provider] ?? "" }
    set { keys[provider] = newValue }
  }
  var connection: ProducerConnection {
    let token = keys[provider] ?? provider.keyVariable.flatMap { ProcessInfo.processInfo.environment[$0] } ?? ""
    return ProducerConnection(provider: provider, model: selection.model,
                              key: token.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  struct Snapshot: Equatable {
    let project: Project
    let workspace: AgentValue
    let selectedTracks: Set<Track.ID>
    let primaryTrack: Track.ID?
    init(_ window: ProjectWindowModel) {
      selectedTracks = window.selectedTrackIDs
      primaryTrack = window.selectedTrackID
      project = window.document.projectIncludingOpenPluginStates()
      workspace = window.workspaceState
    }
  }
  struct Proposal {
    let snapshot: Snapshot
    let commands: [ProducerCommand]
  }
  var pending: Proposal?
  private(set) var audioHits: [ProducerAudioHit] = []

  func importHit(_ hit: ProducerAudioHit, in window: ProjectWindowModel) {
    guard !isResponding, pending == nil, audioHits.contains(hit) else { return }
    messages.append(Message(role: .person, text: "Import “\(hit.title)”"))
    run(in: window) { producer, window in
      try await producer.execute(hit.command, in: window)
    }
  }
  @ObservationIgnored private var expected: Snapshot?

  func send(in window: ProjectWindowModel) {
    let request = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !request.isEmpty, !isResponding, pending == nil else { return }
    let earlier = lastExchange
    let connection = connection
    draft = ""
    messages.append(Message(role: .person, text: request))
    run(in: window) { producer, window in
      if let command = try ProducerCommand.parse(request, in: window) {
        return try await producer.execute(command, in: window)
      }
      if connection.provider == .apple {
        if let reason = producer.unavailableReason { throw AgentError.notPossible(reason) }
        return try await producer.respond(to: request, earlier: earlier, in: window)
      }
      let snapshot = Snapshot(window)
      let song = try await AgentToolbox.call("get_song", arguments: [:], in: window, pitchNaming: AppSettings.agentPitchNaming)
      let response = try await connection.configured().propose(request: request, song: song)
      try Task.checkCancellation()
      guard !response.commands.isEmpty else { return response.reply }
      guard snapshot == Snapshot(window) else { throw Self.stale }
      producer.pending = Proposal(snapshot: snapshot, commands: response.commands)
      return response.reply.isEmpty ? "Review the proposal before applying." : response.reply
    }
  }

  func apply(in window: ProjectWindowModel) {
    guard let proposal = pending, !isResponding else { return }
    pending = nil
    run(in: window) { producer, window in
      guard proposal.snapshot == Snapshot(window) else { throw Self.stale }
      if proposal.commands.count == 1, let command = proposal.commands.first {
        return try await producer.execute(command, in: window)
      }
      if let external = proposal.commands.first(where: { ProducerTransaction.standalone.contains($0.name) }) {
        throw AgentError.notPossible("Request “\(external.title)” separately from other edits. No changes were made.")
      }
      return try await producer.withDraft(in: window) { transaction in
        var replies: [String] = []
        for command in proposal.commands {
          try transaction.checkCurrent()
          replies.append(try await producer.execute(command, in: transaction.draft))
        }
        return replies.joined(separator: "\n")
      }
    }
  }

  private func withDraft(in window: ProjectWindowModel,
                         work: (ProducerTransaction) async throws -> String) async throws -> String {
    guard expected == Snapshot(window) else { throw Self.stale }
    let transaction = try ProducerTransaction(window)
    defer { transaction.close() }
    expected = Snapshot(transaction.draft)
    do {
      let reply = try await work(transaction)
      if let lastFailure { throw AgentError.notPossible(lastFailure) }
      try transaction.commit()
      return reply
    } catch {
      actions = []
      throw error
    }
  }

  static let stale = AgentError.notPossible("The project or selection changed. Ask again to use the current version.")

  private func run(in window: ProjectWindowModel,
                   work: @escaping @MainActor (AssistantModel, ProjectWindowModel) async throws -> String) {
    isResponding = true
    actions = []
    calls = [:]
    callAttempts = 0
    lastFailure = nil
    draftFailures = DraftFailures()
    expected = Snapshot(window)
    task = Task { [weak self, weak window] in
      guard let self else { return }
      defer {
        isResponding = false
        currentAction = nil
        expected = nil
        task = nil
      }
      do {
        guard let window else { return }
        let reply = try await work(self, window)
        try Task.checkCancellation()
        if let lastFailure {
          messages.append(Message(role: .problem, text: lastFailure, actions: actions))
        } else {
          messages.append(Message(role: .assistant, text: reply, actions: actions))
        }
      } catch {
        let text: String
        if Task.isCancelled || error is CancellationError { text = "Stopped." }
        else if error is AgentError || error is EditError || provider != .apple { text = error.localizedDescription }
        else { text = Self.describe(error) }
        messages.append(Message(role: .problem, text: text, actions: actions))
      }
    }
  }

  private func execute(_ command: ProducerCommand, in window: ProjectWindowModel) async throws -> String {
    try Task.checkCancellation()
    guard expected == Snapshot(window) else { throw Self.stale }
    let searching = ["search_local_music", "search_public_audio"].contains(command.name)
    if searching { audioHits = [] }
    currentAction = command.title
    defer { currentAction = nil }
    let value = try await AgentToolbox.call(command.name, arguments: command.arguments, in: window,
                                           pitchNaming: AppSettings.agentPitchNaming)
    expected = Snapshot(window)
    actions.append(command.title)
    if searching {
      let online = command.name == "search_public_audio"
      audioHits = (value.arrayValue ?? []).compactMap { ProducerAudioHit($0, online: online) }
      if audioHits.isEmpty {
        return online ? "No CC0 recordings matched. Try a different search." : "No playable recordings matched. Check that the song is downloaded and unprotected, or use the paperclip to import a file."
      }
      return online ? "Choose a CC0 recording to download to a new track." : "Choose a song from Music to add to a new track."
    }
    if ["import_local_music", "import_public_audio"].contains(command.name) {
      audioHits = []
      return "Added “\(value["title"]?.stringValue ?? "Audio")”. The region is selected. Ask me to split into stems or press Play."
    }
    if command.name == "export_stem" {
      return value["saved"] == true ? "Saved the original stem WAV." : "Export cancelled."
    }
    if let reply = command.reply { return reply }
    if let undone = value["undid"]?.stringValue { return "Undid \(undone)." }
    if let redone = value["redid"]?.stringValue { return "Redid \(redone)." }
    return Self.shortened(value.jsonString, to: 2000)
  }

  func stop() { task?.cancel() }

  func clear() {
    guard !isResponding else { return }
    pending = nil
    messages = []
    audioHits = []
    draft = ""
  }

  // MARK: Answering

  /// The same answer each time, which also keeps the small model from wandering.
  static let options = GenerationOptions(sampling: .greedy)

  /// Most tool calls one request may make: the small model sometimes repeats itself.
  static let maximumToolCalls = 12

  private func respond(to request: String, earlier: String?, in window: ProjectWindowModel) async throws -> String {
    let names = try await Self.toolNames(for: request, earlier: earlier)
    try Task.checkCancellation()
    let editing = names.contains { AgentToolbox.tool(named: $0)?.isReadOnly == false && !ProducerTransaction.standalone.contains($0) }
    if editing {
      guard ProducerTransaction.standalone.isDisjoint(with: names) else {
        throw AgentError.notPossible("Request studio controls separately from project edits.")
      }
      return try await withDraft(in: window) { transaction in
        try await respond(to: request, earlier: earlier, in: transaction.draft, names: names)
      }
    }
    return try await respond(to: request, earlier: earlier, in: window, names: names)
  }

  private func respond(to request: String, earlier: String?, in window: ProjectWindowModel, names: [String]) async throws -> String {
    let tools: [any Tool] = try names.compactMap(AgentToolbox.tool(named:)).map { tool in
      try AgentToolAdapter(tool) { [weak self, weak window] name, arguments in
        guard let self, let window else { return "The song's window has closed." }
        return try await self.call(name, arguments: arguments, in: window)
      }
    }
    let readsOnly = names.allSatisfy { AgentToolbox.tool(named: $0)?.isReadOnly == true }
    do {
      let session = LanguageModelSession(
        tools: tools, instructions: await instructions(in: window, summaryLength: 1_200, earlier: earlier))
      let reply = try await session.respond(to: request, options: Self.options).content
      guard calls.isEmpty, !readsOnly else { return reply }
      // It answered without doing anything: once more, made to use its tools. A repeated call
      // ends that.
      isRequiringTools = true
      defer { isRequiringTools = false }
      let required = LanguageModelSession(tools: tools, instructions: await instructions(in: window, summaryLength: 1_200, earlier: nil))
      do {
        var options = Self.options
        options.toolCallingMode = .required
        return try await required.respond(to: request, options: options).content
      } catch let error as LanguageModelSession.ToolCallError where error.underlyingError is Finished {
        return actions.isEmpty ? "I couldn’t do that." : "Done: \(actions.joined(separator: ", "))."
      }
    } catch where Self.isContextOverflow(error) && calls.isEmpty {
      // Too much for the context before anything changed: again, with less of the song and
      // nothing from before.
      let session = LanguageModelSession(tools: tools, instructions: await instructions(in: window, summaryLength: 300, earlier: nil))
      return try await session.respond(to: request, options: Self.options).content
    }
  }

  /// Ends a request whose model must call tools.
  private struct Finished: Error {}
  @ObservationIgnored private var isRequiringTools = false

  /// The tools a request needs, one to three of them, chosen by a small first request that
  /// sees only their names and first sentences.
  static func toolNames(for request: String, earlier: String?) async throws -> [String] {
    let names = pickableToolNames
    let schema = try GenerationSchema(
      root: DynamicGenerationSchema(
        arrayOf: DynamicGenerationSchema(name: "Tool", description: "A tool's name.", anyOf: names), minimumElements: 1,
        maximumElements: 3),
      dependencies: [])
    let session = LanguageModelSession(instructions: pickerInstructions)
    var prompt = request
    if let earlier { prompt = "(Earlier: \(earlier))\n\(request)" }
    // The schema only lists the names, which the instructions already have.
    let response = try await session.respond(
      to: prompt, schema: schema, includeSchemaInPrompt: false, options: options)
    let chosen = (try? JSONDecoder().decode([String].self, from: Data(response.content.jsonString.utf8))) ?? []
    var unique: [String] = []
    for name in chosen where names.contains(name) && !unique.contains(name) { unique.append(name) }
    return unique
  }

  /// Keep the picker in sync with the exact tools exposed to external agents.
  static let pickableToolNames = AgentToolbox.tools.map(\.name)

  /// The tools by name and title, which is all the picker needs.
  static let pickerInstructions: String = {
    let tools = pickableToolNames.compactMap(AgentToolbox.tool(named:)).map { "\($0.name) (\($0.title))" }
    return """
      Choose the fewest tools (one to three) a music app's assistant needs to do the person's \
      request. It already knows the song's tracks, sections and tempo. Prefer one tool that does \
      the whole job: add_drummer, add_session_player and add_loop make their own tracks.
      Use set_arrangement to lay out song sections such as an intro, verse or chorus in bars. Use create_track for new instrument or audio tracks.
      Use add_effect to put reverb, delay, compression or another new effect on a track. Use set_effect to adjust an existing effect.
      Use export_stem to save one separated track as a WAV. Use studio_action for other exports, recording, importing, Flex, zoom and editing tools. Use set_panel for the mixer or editors.
      search_local_music finds songs in Music. search_public_audio is only for explicit CC0 web searches.
      Tools: \(tools.joined(separator: ", ")).
      """
  }()

  /// The short guide and what's in the song now, cut to `summaryLength` characters.
  private func instructions(in window: ProjectWindowModel, summaryLength: Int, earlier: String?) async -> String {
    let summary = try? await AgentToolbox.call("get_song", arguments: [:], in: window, pitchNaming: AppSettings.agentPitchNaming)
    let tracks = window.project.tracks.enumerated().map { index, track in
      "\(index + 1) \(track.name)" + (track.channel.isMuted ? " (muted)" : "") + (track.channel.isSoloed ? " (solo)" : "")
    }.joined(separator: ", ")
    let song = "Selection: \(window.workspaceState.jsonString). Tracks: \(tracks). "
      + "Tempo: \(summary?["tempo"]?.jsonString ?? "?"). Sections: \(summary?["sections"]?.jsonString ?? "[]")."
    return AgentToolbox.compactInstructions(pitchNaming: AppSettings.agentPitchNaming)
      + "\n\nThe song now (what get_song shows): " + Self.shortened(song, to: summaryLength)
      + (earlier.map { "\n\nBefore this request, \($0)." } ?? "")
  }

  /// This request's tool calls, by name and arguments, with what they returned.
  @ObservationIgnored private var calls: [String: String] = [:]
  @ObservationIgnored private var callAttempts = 0
  /// Why this request's last failed call failed.
  @ObservationIgnored private var lastFailure: String?
  /// Apple Intelligence can retry a transient failure once. The request has no
  /// edit identifiers, so only the exact same command and arguments can recover
  /// it. Editing another track with the same tool must not hide a failed edit.
  struct DraftFailures {
    private var failures: [String: String] = [:]
    private var retried: Set<String> = []

    var remaining: String? { failures.values.first }

    mutating func failed(_ key: String, reason: String) { failures[key] = reason }
    mutating func succeeded(_ key: String) { failures[key] = nil }

    mutating func takeRetry(_ key: String) -> Bool {
      failures[key] != nil && retried.insert(key).inserted
    }
  }
  @ObservationIgnored private var draftFailures = DraftFailures()

  /// Runs one of the model's tool calls on the window, as an MCP agent's would run.
  private func call(_ name: String, arguments: [String: AgentValue], in window: ProjectWindowModel) async throws -> String {
    try Task.checkCancellation()
    if name == "import_public_audio" || name == "import_local_music" {
      return "Let the person select a result in the sidebar to import it."
    }
    let key = name + AgentValue.object(arguments).jsonString
    if let earlier = calls[key], !draftFailures.takeRetry(key) {
      if isRequiringTools { throw Finished() }
      return "That command already returned: \(earlier) Now answer the person."
    }
    guard callAttempts < Self.maximumToolCalls else {
      if isRequiringTools { throw Finished() }
      return "That's enough tool calls for one request. Answer the person now."
    }
    callAttempts += 1
    let result: String
    do {
      result = Self.shortened(try await execute(ProducerCommand(name: name, arguments: arguments), in: window), to: 800)
      draftFailures.succeeded(key)
      lastFailure = draftFailures.remaining
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      if window.producerHost != nil { draftFailures.failed(key, reason: error.localizedDescription) }
      lastFailure = error.localizedDescription
      result = "That didn't work: \(error.localizedDescription)"
    }
    calls[key] = result
    return result
  }

  static func isContextOverflow(_ error: any Error) -> Bool {
    if let error = error as? LanguageModelError, case .contextSizeExceeded = error { return true }
    if let error = error as? LanguageModelSession.GenerationError, case .exceededContextWindowSize = error { return true }
    if let error = error as? LanguageModelSession.ToolCallError { return isContextOverflow(error.underlyingError) }
    // The on-device model also reports it with a private error type.
    return String(describing: error).contains("maximum allowed")
  }

  /// The last request and reply, so "make it louder" knows what "it" is.
  private var lastExchange: String? {
    guard let reply = messages.last, reply.role == .assistant,
      let request = messages.dropLast().last, request.role == .person
    else { return nil }
    return Self.shortened("the person asked “\(request.text)”; you replied “\(reply.text)”", to: 400)
  }

  static func shortened(_ text: String, to length: Int) -> String {
    text.count <= length ? text : String(text.prefix(length)) + "…"
  }

  static func describe(_ error: any Error) -> String {
    if isContextOverflow(error) {
      return "That was too much for the on-device model at once. Try asking for one thing at a time."
    }
    if let explanation = explanation(of: SystemLanguageModel.default.availability) { return explanation }
    return "The assistant couldn’t answer: \(error.localizedDescription)"
  }
}

extension ProjectWindowModel {
  func toggleAssistant() {
    isAssistantVisible.toggle()
  }
}
