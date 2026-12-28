import CadenceCore
import CadenceEngine
import Foundation

/// Run the proposal against an isolated project, including any newly rendered audio.
/// No live undo group spans an await, so a concurrent user edit never becomes part of
/// the proposal and a failed proposal never needs to undo someone else's work.
@MainActor
final class ProducerTransaction {
  let live: ProjectWindowModel
  let draft: ProjectWindowModel
  private let before: AssistantModel.Snapshot
  private var committed = false

  /// These commands affect playback, disk, history, external services or UI outside
  /// the project. They must run alone, never halfway through a batch.
  static let standalone: Set<String> = [
    "play", "stop", "undo", "redo", "save", "bounce", "export_stem", "studio_action", "set_panel", "seek",
    "import_local_music", "import_public_audio", "search_local_music", "search_public_audio"
  ]

  init(_ window: ProjectWindowModel) throws {
    guard !window.engine.isRecording else { throw AgentError.notPossible("Stop recording before applying a proposal.") }
    live = window
    before = .init(window)
    draft = ProjectWindowModel(document: window.document.makeProducerDraft(from: before.project), producerHost: window)
  }

  func checkCurrent() throws {
    try Task.checkCancellation()
    guard before == .init(live) else { throw AssistantModel.stale }
  }

  func commit() throws {
    try checkCurrent()
    if before.project != draft.project {
      // Settle the live plug-in controls as the undo baseline, just as the
      // single set_effect path does. Nothing here suspends or opens an undo group.
      let editor = live.document.editor
      let stored = editor.project
      if stored != before.project { editor.load(before.project) }
      do {
        try editor.perform(ApplyProposal(project: draft.project), undoManager: live.undoManager)
      } catch {
        if stored != before.project { editor.load(stored) }
        throw error
      }
      live.document.adoptAudio(from: draft.document)
      committed = true
      live.projectDidChange()
    }
    if live.selectedTrackID != draft.selectedTrackID || live.selectedTrackIDs != draft.selectedTrackIDs
      || live.selectedRegionIDs != draft.selectedRegionIDs {
      var tracks = Array(draft.selectedTrackIDs)
      if let first = draft.selectedTrackID {
        tracks.removeAll { $0 == first }
        tracks.insert(first, at: 0)
      }
      live.selectTracks(tracks, regions: Array(draft.selectedRegionIDs))
    }
  }

  func close() {
    draft.engine.shutDown()
    if !committed { try? FileManager.default.removeItem(at: draft.document.stagingDirectory) }
  }

  private struct ApplyProposal: EditCommand {
    let project: Project
    let actionName = "AI Producer Edits"
    func apply(to target: inout Project) { target = project }
  }
}
