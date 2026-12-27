import Foundation
import CadenceCore

/// Per-user local configuration for the native studio. Never access Keychain or embed
/// credentials in the project, preferences, application bundle or conversation.
enum ProducerCredentials {
  static var folder: URL {
    URL.applicationSupportDirectory.appending(path: "Cadence Studio/Private", directoryHint: .isDirectory)
  }

  static func file(for provider: ProducerProvider, in directory: URL = folder) -> URL? {
    guard let name = provider.keyFile else { return nil }
    return directory.appendingPathComponent(name)
  }

  static func read(_ provider: ProducerProvider, in directory: URL = folder) throws -> String {
    guard let file = file(for: provider, in: directory), FileManager.default.fileExists(atPath: file.path) else { return "" }
    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
    guard attrs[.type] as? FileAttributeType == .typeRegular,
          let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
          (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
      throw AgentError.notPossible("Check permissions for the private Cadence key file. Only your Mac account should have access.")
    }
    return try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func save(_ key: String, for provider: ProducerProvider, in directory: URL = folder) throws {
    let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, !value.contains(where: \.isWhitespace), let target = file(for: provider, in: directory) else {
      throw AgentError.notPossible("Enter a valid key to save.")
    }
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let tmp = directory.appendingPathComponent(UUID().uuidString)
    let fd = open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw AgentError.notPossible("Couldn’t create the private settings file.") }
    defer { try? fm.removeItem(at: tmp) }
    let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try stream.write(contentsOf: Data(value.utf8))
    try stream.close()
    guard rename(tmp.path, target.path) == 0 else { throw AgentError.notPossible("Couldn’t save the key.") }
  }
}
