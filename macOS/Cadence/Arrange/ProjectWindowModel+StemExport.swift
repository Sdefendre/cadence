//
//  ProjectWindowModel+StemExport.swift
//  Cadence
//

import AppKit
import CadenceCore
import Foundation
import UniformTypeIdentifiers

extension ProjectWindowModel {
  /// Whether this is one of the audio tracks made by Split into Stems. Source recordings and
  /// ordinary audio tracks use the Bounce and Export All Tracks commands instead.
  func canExportStem(_ trackID: Track.ID) -> Bool {
    (try? stemExportSource(for: trackID)) != nil
  }

  /// The original WAV produced by the local splitter for a stem track. This deliberately does
  /// not bounce the channel, so mute, solo, faders, plug-ins and automation cannot affect it.
  func stemExportSource(for trackID: Track.ID) throws -> URL {
    guard let stem = CompareStemMix.stemInfo(for: trackID, in: project),
          let region = project.region(withID: stem.regionID),
          case .audio(let content) = region.content,
          let file = project.audioFile(withID: content.fileID),
          let source = document.url(for: file),
          source.pathExtension.lowercased() == "wav"
    else {
      throw AgentError.notPossible("This separated stem’s WAV file is unavailable.")
    }
    return source
  }

  /// Copies the splitter's original WAV to a caller-chosen destination. Kept separate from the
  /// save panel so tests and other native controls can verify it without changing a project.
  /// A caller must explicitly opt into replacement after it has obtained confirmation.
  func exportStem(_ trackID: Track.ID, to destination: URL, replacingExisting: Bool = false) async throws {
    guard destination.pathExtension.lowercased() == "wav" else {
      throw AgentError.notPossible("Export the stem as a WAV file.")
    }
    let source = try stemExportSource(for: trackID)
    try await audioExportWriter.write(source, to: destination, replacingExisting: replacingExisting, protecting: projectAudioURLs)
  }

  /// Runs the native export interaction. `false` means the person cancelled the Save panel.
  /// Validation and writing errors are thrown so AI and UI callers can report the same failure.
  @discardableResult
  func requestStemExport(_ trackID: Track.ID) async throws -> Bool {
    try Task.checkCancellation()
    guard !isExportingStem else { throw AgentError.notPossible("A WAV export is already in progress.") }
    guard let track = project.track(withID: trackID) else {
      throw AgentError.notPossible("Select a separated stem track to export.")
    }
    _ = try stemExportSource(for: trackID)
    isExportingStem = true
    defer { isExportingStem = false }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.wav]
    panel.nameFieldStringValue = "\(track.name).wav"
    panel.canCreateDirectories = true
    guard let destination = await exportDestination(panel) else { return false }
    try await exportStem(trackID, to: destination, replacingExisting: true)
    return true
  }

  /// Shows the native Save panel for one separated audio track. The panel performs overwrite
  /// confirmation, then the source WAV is copied byte-for-byte.
  func showStemExporter(_ trackID: Track.ID) {
    guard let track = project.track(withID: trackID) else { return }
    Task {
      do {
        _ = try await requestStemExport(trackID)
      } catch is CancellationError {
        return
      } catch {
        errorMessage = "“\(track.name)” couldn’t be exported: \(error.localizedDescription)"
      }
    }
  }
}
