import Foundation
import CadenceCore

/// The official CLI owns authentication. Only a proposal is returned to the DAW.
/// No OAuth tokens or provider keys are read from the user's Codex configuration.
nonisolated enum ProducerChatGPT {
  private static var executable: URL? {
    let paths = [
      "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
      "/Applications/Codex.app/Contents/Resources/codex",
      "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
      FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".bun/bin/codex").path
    ]
    return paths.first(where: FileManager.default.isExecutableFile).map { URL(fileURLWithPath: $0) }
  }

  static let arguments = [
    "exec", "--ignore-user-config", "--ignore-rules", "--no-read-memories", "--no-subagents",
    "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--web-search", "disabled",
    "--disable", "apps", "--disable", "plugins", "--disable", "shell_tool", "--disable", "unified_exec",
    "--disable", "hooks", "--disable", "memories", "--disable", "shell_snapshot",
    "-c", "forced_login_method=\"chatgpt\"", "-c", "project_doc_max_bytes=0", "--color", "never"
  ]

  static func checkLogin() async throws {
    guard let executable else {
      throw AgentError.notPossible("Install the ChatGPT desktop app or Codex CLI and sign in with ChatGPT.")
    }
    let login = try await run(executable, ["login", "status"], in: FileManager.default.temporaryDirectory, statusOnly: true)
    guard login.lowercased().contains("logged in using chatgpt") else {
      throw AgentError.notPossible("Run codex login and choose Sign in with ChatGPT. Cadence will not switch to API billing.")
    }
  }

  static func reply(to prompt: String, model: String) async throws -> Data {
    try await checkLogin()
    try Task.checkCancellation()
    guard let executable else { throw AgentError.notPossible("Codex CLI unavailable.") }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Cadence-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let schema = folder.appendingPathComponent("proposal.json")
    let output = folder.appendingPathComponent("reply.json")
    // Strict structured output needs a fixed shape. Each arguments field is a JSON-encoded object.
    let format = """
      {"type":"object","properties":{"reply":{"type":"string"},"commands":{"type":"array","items":{
        "type":"object","properties":{"name":{"type":"string"},"arguments":{"type":"string"}},
        "required":["name","arguments"],"additionalProperties":false}}},
        "required":["reply","commands"],"additionalProperties":false}
      """
    try Data(format.utf8).write(to: schema)
    var args = arguments + ["--output-schema", schema.path, "--output-last-message", output.path]
    if !model.isEmpty { args += ["--model", model] }
    _ = try await run(executable, args + ["-"], in: folder, input: prompt)
    try Task.checkCancellation()
    return try Data(contentsOf: output)
  }

  private static func run(_ executable: URL, _ arguments: [String], in directory: URL,
                          statusOnly: Bool = false, input: String = "") async throws -> String {
    let process = Process()
    process.executableURL = executable
    process.currentDirectoryURL = directory
    process.arguments = arguments
    let allowed = ["HOME", "USER", "TMPDIR", "LANG", "CODEX_HOME", "LOGNAME"]
    var env = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
    env["PATH"] = "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:" + FileManager.default.homeDirectoryForCurrentUser.path + "/.bun/bin"
    process.environment = env
    let status = Pipe()
    let stdin = Pipe()
    process.standardInput = statusOnly ? FileHandle.nullDevice : stdin
    process.standardOutput = statusOnly ? status : FileHandle.nullDevice
    process.standardError = statusOnly ? status : FileHandle.nullDevice
    try Task.checkCancellation()
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    if !statusOnly {
      try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
      try stdin.fileHandleForWriting.close()
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(statusOnly ? 10 : 150))
    while process.isRunning {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw AgentError.notPossible("ChatGPT timed out. Try a smaller request.") }
      try await Task.sleep(for: .milliseconds(100))
    }
    if statusOnly {
      return String(decoding: status.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
    guard process.terminationStatus == 0 else {
      throw AgentError.notPossible("ChatGPT via Codex could not complete the request. Check sign-in, model availability and plan limits. No API fallback was used.")
    }
    return ""
  }
}
