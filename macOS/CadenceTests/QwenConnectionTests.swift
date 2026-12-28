import Foundation
import Network
import MCP
import CadenceCore
import Testing

@testable import Cadence

/// Real HTTP over an isolated loopback port. No model process, key or user settings.
private actor QwenStub {
  let listener: NWListener
  private(set) var received: [ParsedRequest] = []
  private let reply: Data
  private let status: Int

  init(reply: AgentValue, status: Int = 200) throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    listener = try NWListener(using: parameters)
    self.reply = Data(reply.jsonString.utf8)
    self.status = status
  }

  func start() async throws -> UInt16 {
    listener.newConnectionHandler = { [weak self] connection in
      Task { await self?.respond(connection) }
    }
    try await withCheckedThrowingContinuation { continuation in
      let once = ResumeOnce(continuation)
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready: once.resume()
        case .failed(let error), .waiting(let error): once.resume(throwing: error)
        case .cancelled: once.resume(throwing: CancellationError())
        default: break
        }
      }
      listener.start(queue: .global(qos: .userInitiated))
    }
    return try #require(listener.port?.rawValue)
  }

  private func respond(_ connection: NWConnection) async {
    connection.start(queue: .global(qos: .userInitiated))
    defer { connection.cancel() }
    let channel = HTTPChannel(connection)
    do {
      received.append(try await channel.readRequest())
      await channel.write(status: status, headers: ["Content-Type": "application/json"], body: reply)
    } catch {
      await channel.write(status: 400, headers: [:], body: Data())
    }
  }
}

@MainActor
struct QwenConnectionTests {
  @Test func localProposalUsesThePrivateSummaryOverHTTP() async throws {
    let edit: AgentValue = ["reply": "Ready", "commands": [
      ["name": "update_track", "arguments": ["track": "Audio track 1", "mute": true]]
    ]]
    let server = try QwenStub(reply: ["choices": [["message": ["content": .string(edit.jsonString)]]]])
    defer { server.listener.cancel() }
    let connection = ProducerConnection(provider: .qwen, model: "test-local", key: "unused-key", qwenPort: try await server.start())
    let song: AgentValue = ["name": "Private Project", "tracks": [
      ["id": "aaaa1111", "name": "Private Demo", "kind": "audio", "number": 1, "regions": 1, "path": "/private/path.mp3"]
    ]]
    let plan = try await connection.propose(request: "Mute the first track", song: song)
    let requests = await server.received
    #expect(requests.count == 1)
    let request = try #require(requests.first)
    #expect(request.http.method == "POST")
    #expect(request.path == "/v1/chat/completions")
    #expect(request.http.header("Authorization") == nil)
    #expect(request.http.header("Content-Type") == "application/json")
    let body = try #require(request.http.body)
    let payload = try JSONDecoder().decode(AgentValue.self, from: body)
    #expect(payload["model"] == "test-local")
    #expect(payload["stream"] == false)
    #expect(payload["chat_template_kwargs"]?["enable_thinking"] == false)
    let prompt = try #require(payload["messages"]?.arrayValue?.first?["content"]?.stringValue)
    #expect(prompt.contains("Mute the first track"))
    #expect(prompt.contains("aaaa1111") && prompt.contains("Audio track 1"))
    for secret in ["Private Demo", "Private Project", "/private/path.mp3", "unused-key"] {
      #expect(!payload.jsonString.contains(secret))
    }
    #expect(plan.commands.count == 1)
    #expect(plan.commands.first?.name == "update_track")
    #expect(plan.commands.first?.arguments["track"] == "aaaa1111")
    #expect(plan.commands.first?.arguments["mute"] == true)
  }

  @Test func modelDiscoveryUsesTheSameLocalServer() async throws {
    let server = try QwenStub(reply: ["data": [["id": "model-b"], ["id": "model-a"]]])
    defer { server.listener.cancel() }
    let connection = ProducerConnection(provider: .qwen, model: "test", key: "", qwenPort: try await server.start())
    let models = try await connection.listModels()
    #expect(models == ["model-a", "model-b"])
    let requests = await server.received
    let request = try #require(requests.first)
    #expect(request.http.method == "GET")
    #expect(request.path == "/v1/models")
    #expect(request.http.header("Authorization") == nil)
  }

  @Test func localServerErrorsDoNotBecomeEdits() async throws {
    let server = try QwenStub(reply: ["error": "not loaded"], status: 503)
    defer { server.listener.cancel() }
    let connection = ProducerConnection(provider: .qwen, model: "test", key: "", qwenPort: try await server.start())
    do {
      _ = try await connection.propose(request: "Set tempo to 110", song: [:])
      Issue.record("Expected an HTTP error")
    } catch {
      #expect(error.localizedDescription.contains("HTTP 503"))
    }
    #expect(await server.received.count == 1)
  }
}
