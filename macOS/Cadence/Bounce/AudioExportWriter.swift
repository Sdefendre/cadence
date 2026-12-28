//
//  AudioExportWriter.swift
//  Cadence
//

import AppKit
import CadenceCore

/// Everything that can wait on storage happens here. The window supplies URLs only.
/// Keep the input until the entire save succeeds so a failed batch can be retried.
nonisolated struct AudioExportWriter: Sendable {
  var copy: @Sendable (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }

  @concurrent
  static func createFolder(_ folder: URL) async throws {
    try Task.checkCancellation()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  @concurrent
  func write(
    _ source: URL, to destination: URL, replacingExisting: Bool, protecting assets: [URL]
  ) async throws {
    try Task.checkCancellation()
    let files = FileManager.default
    let exists = files.fileExists(atPath: destination.path)
    if exists && !replacingExisting { throw CocoaError(.fileWriteFileExists) }
    let existing = exists ? try destination.resourceValues(forKeys: [.fileResourceIdentifierKey, .isRegularFileKey]) : nil
    if let existing {
      guard existing.isRegularFile == true, let target = existing.fileResourceIdentifier else {
        throw AgentError.notPossible("Choose a regular audio file outside the project.")
      }
      // File identity catches hard links and case variants as well as the original URL.
      for url in assets where files.fileExists(atPath: url.path) {
        let asset = try url.resourceValues(forKeys: [.fileResourceIdentifierKey])
        guard !target.isEqual(asset.fileResourceIdentifier) else {
          throw AgentError.notPossible("Choose a different file. This recording belongs to the project.")
        }
      }
    }

    // Stage on the destination volume so the old file remains usable throughout a slow copy.
    let temporary = destination.deletingLastPathComponent()
      .appending(path: ".\(UUID().uuidString).\(destination.pathExtension)")
    defer { try? files.removeItem(at: temporary) }
    try Task.checkCancellation()
    try copy(source, temporary)
    try Task.checkCancellation()
    if let target = existing?.fileResourceIdentifier {
      // A different file may have taken this name while the drive was busy.
      var current = destination
      current.removeAllCachedResourceValues()
      let identity = try current.resourceValues(forKeys: [.fileResourceIdentifierKey])
      guard target.isEqual(identity.fileResourceIdentifier) else { throw CocoaError(.fileWriteFileExists) }
      try Task.checkCancellation()
      _ = try files.replaceItemAt(destination, withItemAt: temporary)
    } else {
      try files.moveItem(at: temporary, to: destination)
    }
  }
}

extension ProjectWindowModel {
  var projectAudioURLs: [URL] {
    (project.audioFiles + project.tracks.compactMap(\.freezeFile)).compactMap { document.url(for: $0) }
  }

  /// Prefer a document sheet. Bounce already occupies that slot, so keep the
  /// picker in front with AppKit's modal loop for the destination choice only.
  /// The panel closes before the worker checks or writes any files.
  func exportDestination(_ panel: NSSavePanel) async -> URL? {
    let response: NSApplication.ModalResponse
    if bounce == nil, let window = hostWindow, window.attachedSheet == nil {
      response = await panel.beginSheetModal(for: window)
    } else {
      response = panel.runModal()
    }
    return response == .OK ? panel.url : nil
  }
}
