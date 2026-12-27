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
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    let body = try JSONDecoder().decode(AgentValue.self, from: #require(request.httpBody))
    let prompt = try #require(body["messages"]?.arrayValue?.first?["content"]?.stringValue)
    #expect(AgentToolbox.tools.allSatisfy { prompt.contains($0.name + "(") })
    #expect(body["response_format"]?["type"] == "json_object")
    let router = ProducerConnection(provider: .openRouter, model: ProducerProvider.openRouter.defaultModel, key: "synthetic-router")
    let routerReq = try router.makeRequest(request: "Mix", song: [:])
    let routerBody = try JSONDecoder().decode(AgentValue.self, from: #require(routerReq.httpBody))
    #expect(routerBody["tools"]?.arrayValue?.count == AgentToolbox.tools.count)
    #expect(routerBody["model"] == "deepseek/deepseek-v4.1-flash-1214")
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

  @Test func perProviderKeysAndSubscription() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try ProducerCredentials.save("synthetic-router", for: .openRouter, in: folder)
    #expect(try ProducerCredentials.read(.openRouter, in: folder) == "synthetic-router")
    #expect(try ProducerCredentials.read(.openAI, in: folder).isEmpty)
    #expect(ProducerCredentials.file(for: .chatGPT, in: folder) == nil)
    #expect(ProducerProvider.chatGPT.endpoint == nil)
    #expect(ProducerChatGPT.arguments.contains("read-only"))
    let chat = ProducerConnection(provider: .chatGPT, model: "", key: "")
    let plan = try chat.parsePlan(["reply": "Change tempo", "commands": [["name": "set_tempo", "arguments": #"{"bpm":110}"#]]])
    #expect(plan.commands.first?.arguments["bpm"] == 110)
  }
}
