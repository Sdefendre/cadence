import Foundation
import CadenceCore
import CadenceEngine
import Testing

@testable import Cadence

@MainActor
@Suite(.serialized)
struct CadenceProducerTests {
  private func send(_ prompt: String, to window: ProjectWindowModel) async throws {
    window.assistant.draft = prompt
    window.assistant.send(in: window)
    while window.assistant.isResponding { try await Task.sleep(for: .milliseconds(10)) }
  }

  @Test func sidebarUsesFullRegistryAndControlsPlaybackViewsAndStems() async throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    #expect(window.isAssistantVisible)
    #expect(Set(AssistantModel.pickableToolNames) == Set(AgentToolbox.tools.map(\.name)))
    try await send(#"/create_track {"kind":"audio","name":"Demo Vocals"}"#, to: window)
    try await send("Mute vocals", to: window)
    #expect(window.project.tracks.first?.channel.isMuted == true)
    try await send("Unmute vocals", to: window)
    #expect(window.project.tracks.first?.channel.isMuted == false)
    try await send("Show mixer", to: window)
    #expect(window.bottomPane == .mixer)
    try await send("Show mixer", to: window)
    #expect(window.bottomPane == .mixer)
    try await send("Hide mixer", to: window)
    #expect(window.bottomPane == nil)
    try await send(#"/select_items {"tracks":["Demo Vocals"]}"#, to: window)
    #expect(window.selectedTrack?.name == "Demo Vocals")
    try await send(#"/studio_action {"action":"scissors"}"#, to: window)
    #expect(window.tool == .scissors)
    try await send("Set tempo to 103 BPM", to: window)
    #expect(window.project.tempoMap.tempo(at: .zero) == 103)
    try await send("Split into stems and mute vocals", to: window)
    #expect(window.assistant.messages.last?.role == .problem)
    #expect(window.stemSplit == nil)
  }

  @Test func staleNetworkPlanCannotEditAnotherSelection() async throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    let producer = window.assistant
    let before = window.project
    producer.pending = .init(snapshot: .init(window), commands: [.init(name: "set_tempo", arguments: ["bpm": 105])])
    window.toggleMixer()
    producer.apply(in: window)
    while producer.isResponding { try await Task.sleep(for: .milliseconds(10)) }
    #expect(producer.messages.last?.role == .problem)
    #expect(window.project == before)
  }

  @Test func providerRequestsAndRepliesAreScoped() throws {
    let qwen = ProducerConnection(provider: .qwen, model: "test", key: "")
    let request = try qwen.makeRequest(request: "Show the mixer", song: [:])
    #expect(request.url?.host == "127.0.0.1")
    #expect(request.url?.port == 8080)
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    let body = try JSONDecoder().decode(AgentValue.self, from: #require(request.httpBody))
    let prompt = try #require(body["messages"]?.arrayValue?.first?["content"]?.stringValue)
    #expect(AgentToolbox.tools.allSatisfy { prompt.contains($0.name + "(") })
    #expect(body["response_format"]?["type"] == "json_object")
    let router = ProducerConnection(provider: .openRouter, model: "openrouter/free", key: "synthetic-router")
    let routerReq = try router.makeRequest(request: "Mix", song: [:])
    let routerBody = try JSONDecoder().decode(AgentValue.self, from: #require(routerReq.httpBody))
    #expect(routerBody["tools"]?.arrayValue?.count == AgentToolbox.tools.count)
    #expect(routerBody["model"] == "openrouter/free")
    #expect(routerBody["response_format"] == nil)
    #expect(routerReq.url?.host == "openrouter.ai")
    let function: AgentValue = ["name": "set_panel", "arguments": #"{"panel":"mixer","visible":true}"#]
    let response = try qwen.parse(["choices": [["message": ["tool_calls": [["function": function]]]]]])
    #expect(response.commands.first?.arguments["panel"] == "mixer")
    let cloud = ProducerConnection(provider: .openAI, model: "test", key: "synthetic-token")
    let req = try cloud.makeRequest(request: "Mute vocals", song: [:])
    #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-token")
    #expect(req.url?.path == "/v1/responses")
    #expect(throws: AgentError.self) { try cloud.makeRequest(request: "synthetic-token", song: [:]) }
    #expect(throws: AgentError.self) {
      try cloud.parse(["output": [["type": "function_call", "name": "unknown", "arguments": "{}"]]])
    }
    let parsed = try cloud.parse(["output": [["type": "function_call", "name": "split_stems", "arguments": #"{"muteVocals":true}"#]]])
    #expect(parsed.commands.first?.arguments["muteVocals"] == true)
  }

  @Test func deepSeekRequestsOnePlanForTheEntireEdit() throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    let prompt = "Split the track, mute the vocals and add new tracks."
    #expect(try ProducerCommand.parse(prompt, in: window) == nil)
    let router = ProducerConnection(provider: .openRouter, model: ProducerProvider.openRouter.defaultModel, key: "synthetic-router")
    let request = try router.makeRequest(request: prompt, song: ["title": "User metadata"])
    let body = try JSONDecoder().decode(AgentValue.self, from: #require(request.httpBody))
    #expect(body["model"] == "deepseek/deepseek-v4.1-flash-1214")
    #expect(body["response_format"]?["type"] == "json_object")
    #expect(body["temperature"] == 0)
    #expect(body["tools"] == nil && body["tool_choice"] == nil)
    let messages = try #require(body["messages"]?.arrayValue)
    #expect(messages.map { $0["role"] } == ["system", "user"])
    let instructions = try #require(messages.first?["content"]?.stringValue)
    #expect(AgentToolbox.tools.allSatisfy { instructions.contains($0.name) })
    #expect(!instructions.contains("User metadata"))
    #expect(messages.last?["content"]?.stringValue?.contains(prompt) == true)
  }

  @Test func deepSeekRejectsTruncatedAndMalformedBatches() throws {
    let router = ProducerConnection(provider: .openRouter, model: ProducerProvider.deepSeek1214, key: "")
    let split: AgentValue = ["name": "split_stems", "arguments": ["muteVocals": true]]
    func response(_ plan: AgentValue, finish: AgentValue = "stop") -> AgentValue {
      ["choices": [["finish_reason": finish, "message": ["content": .string(plan.jsonString)]]]]
    }
    #expect(throws: AgentError.self) { try router.parse(response(["commands": [split]], finish: "length")) }
    #expect(throws: AgentError.self) { try router.parse(response(["reply": "Ready"])) }
    #expect(throws: AgentError.self) {
      try router.parse(response(["commands": [split, ["name": "create_track", "arguments": ["count": 2]]]]))
    }
    #expect(throws: AgentError.self) {
      try router.parse(response(["commands": .array(Array(repeating: split, count: 13))]))
    }
    let answer = try router.parse(response(["reply": "Which recording?", "commands": []]))
    #expect(answer.commands.isEmpty && answer.reply == "Which recording?")
  }

  @Test func thePinnedModelSurvivesNewWindowsAndTemporaryChanges() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = AssistantModel(defaults: defaults)
    #expect(first.provider == .apple)
    first.provider = .openRouter
    first.apiKey = "session-only-key"
    #expect(AssistantModel(defaults: defaults).provider == .apple)
    first.selection.save(to: defaults)
    first.modelName = "openrouter/free"
    first.provider = .qwen

    let reopened = AssistantModel(defaults: defaults)
    #expect(reopened.provider == .openRouter)
    #expect(reopened.modelName == "deepseek/deepseek-v4.1-flash-1214")
    #expect(reopened.selection.title == "DeepSeek 1214")
    #expect(reopened.keys.isEmpty)
    let stored = defaults.dictionary(forKey: ProducerSelection.preferenceKey) as? [String: String]
    #expect(stored == ["provider": "OpenRouter", "model": ProducerProvider.deepSeek1214])

    first.modelName = "  custom-model  "
    first.selection.save(to: defaults)
    #expect(AssistantModel(defaults: defaults).modelName == "custom-model")
    #expect(reopened.provider == .openRouter)
    first.provider = .chatGPT
    first.selection.save(to: defaults)
    #expect(AssistantModel(defaults: defaults).provider == .chatGPT)
    first.provider = .apple
    first.selection.save(to: defaults)
    #expect(AssistantModel(defaults: defaults).selection == .initial)
  }

  @Test func invalidDefaultsFallBackToLocalAndBlankModelsCannotReplaceAPin() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for invalid in [["provider": "missing", "model": "abc"], ["provider": "OpenRouter", "model": " "]] {
      defaults.set(invalid, forKey: ProducerSelection.preferenceKey)
      #expect(AssistantModel(defaults: defaults).provider == .apple)
    }
    let producer = AssistantModel(defaults: defaults)
    producer.provider = .openRouter
    producer.selection.save(to: defaults)
    producer.modelName = "   "
    #expect(!producer.selection.isValid)
    producer.selection.save(to: defaults)
    #expect(AssistantModel(defaults: defaults).modelName == ProducerProvider.deepSeek1214)
  }

  @Test func perProviderKeysAndSubscription() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try ProducerCredentials.save("synthetic-router", for: .openRouter, in: folder)
    #expect(try ProducerCredentials.read(.openRouter, in: folder) == "synthetic-router")
    #expect(try ProducerCredentials.read(.openAI, in: folder).isEmpty)
    #expect(ProducerCredentials.file(for: .chatGPT, in: folder) == nil)
    #expect(ProducerProvider.chatGPT.endpoint(qwenPort: 8080) == nil)
    #expect(ProducerChatGPT.arguments.contains("read-only"))
    let chat = ProducerConnection(provider: .chatGPT, model: "", key: "")
    let plan = try chat.parsePlan(["reply": "Change tempo", "commands": [["name": "set_tempo", "arguments": #"{"bpm":110}"#]]])
    #expect(plan.commands.first?.arguments["bpm"] == 110)
  }

  @Test func producerUnderstandsLibraryRequestsAndCreatesNamedTracks() async throws {
    let window = ProjectWindowModel(document: CadenceDocument(project: Project()))
    defer { window.engine.shutDown() }
    let local = try #require(try ProducerCommand.parse("Search my Apple Music library for Rain", in: window))
    #expect(local.name == "search_local_music")
    #expect(local.arguments["query"] == "Rain")
    let publicAudio = try #require(try ProducerCommand.parse("Search online for beach ambience", in: window))
    #expect(publicAudio.name == "search_public_audio")
    #expect(publicAudio.arguments["query"] == "beach ambience")
    try await send("Add a new audio track called Room Mic", to: window)
    #expect(window.project.tracks.last?.name == "Room Mic")
    #expect(window.project.tracks.last?.kind == .audio)
    let split = try ProducerCommand.parse("Split the track and mute the vocals", in: window)
    #expect(split?.name == "split_stems")
    #expect(split?.arguments["muteVocals"] == true)
  }
}
