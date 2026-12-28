//
//  StemSplitView.swift
//  Cadence
//

import CadenceCore
import CadenceEngine
import SwiftUI

/// The Stem Splitter dialog's state: which region, whether to mute it, and the split's
/// progress once it has started.
@MainActor
@Observable
final class StemSplitModel {
  struct SourcePreview: Equatable {
    let url: URL
    let startFrame: Int64
    let frames: Int64
  }

  let regionID: Region.ID
  var mutesOriginal = true
  var muteVocals = false
  var sixStems = false
  var modelURL: URL? {
    sixStems ? Bundle.main.url(forResource: "htdemucs_6s", withExtension: "safetensors") : ProjectWindowModel.stemModelURL
  }
  var createdTracks: [Track] = []
  var progress: Double?
  /// A separate one-shot preview of the source region. It never uses the project's transport,
  /// so it can keep playing while the model works and never starts recording or a microphone.
  var isPreviewingSource = false
  /// Captured from the window that starts the split. An AI draft can have earlier proposed
  /// edits, so looking this up later in the host window could preview a different region.
  var sourcePreviewRange: SourcePreview?
  @ObservationIgnored let sourcePreview = LoopPreviewEngine()
  @ObservationIgnored var task: Task<Void, Never>?

  static func sourcePreviewRange(region: Region, file: AudioFileReference, url: URL, tempoMap: TempoMap) -> SourcePreview? {
    guard case .audio(let content) = region.content, content.fileID == file.id else { return nil }
    let seconds = (tempoMap.seconds(at: region.end) - tempoMap.seconds(at: region.start)) * content.stretch
    let count = seconds * file.sampleRate
    guard count >= 1, count < Double(Int64.max) else { return nil }
    let frames = Int64(count)
    return SourcePreview(url: url, startFrame: content.fileStartFrame, frames: frames)
  }

  init(regionID: Region.ID) {
    self.regionID = regionID
  }
}

extension ProjectWindowModel {
  /// The audio region Split into Stems would split: the one selected.
  var stemSplitTarget: Region? {
    guard selectedRegionIDs.count == 1, let id = selectedRegionIDs.first, let region = project.region(withID: id),
      case .audio = region.content
    else { return nil }
    return region
  }

  /// The model the Stem Splitter runs, bundled with the app.
  static var stemModelURL: URL? { Bundle.main.url(forResource: "htdemucs", withExtension: "th") }

  /// Keeps every entry point, including an AI proposal's staged window, on the same
  /// preview lifecycle.
  func makeStemSplitModel(regionID: Region.ID) -> StemSplitModel {
    let dialog = StemSplitModel(regionID: regionID)
    if let region = project.region(withID: regionID), case .audio(let content) = region.content,
      let file = project.audioFiles.first(where: { $0.id == content.fileID }), let url = document.url(for: file)
    {
      dialog.sourcePreviewRange = StemSplitModel.sourcePreviewRange(region: region, file: file, url: url, tempoMap: project.tempoMap)
    }
    dialog.sourcePreview.onFinish = { [weak dialog] in dialog?.isPreviewingSource = false }
    return dialog
  }

  /// Track › Split into Stems…: opens its dialog for the selected audio region.
  func showStemSplit() {
    guard let region = stemSplitTarget else {
      errorMessage = "Select one audio region to split into stems."
      return
    }
    engine.stop()
    stemSplit = makeStemSplitModel(regionID: region.id)
  }

  func closeStemSplit() {
    stopStemSourcePreview()
    stemSplit?.task?.cancel()
    stemSplit = nil
  }

  /// Plays the exact source range that will be separated. The independent preview engine
  /// deliberately ignores the source track's mute and solo state.
  func toggleStemSourcePreview() {
    guard let dialog = stemSplit else { return }
    if dialog.isPreviewingSource {
      stopStemSourcePreview()
      return
    }
    guard let range = dialog.sourcePreviewRange else {
      errorMessage = "The source recording is unavailable for preview."
      return
    }
    do {
      if engine.isPlaying { engine.stop() }
      try dialog.sourcePreview.play(range.url, startingAt: range.startFrame, frames: range.frames,
                                   deviceUID: AppSettings.audioOutput.deviceUID)
      dialog.isPreviewingSource = dialog.sourcePreview.isPlaying
    } catch {
      stopStemSourcePreview()
      errorMessage = "The source recording couldn’t be previewed: \(error.localizedDescription)"
    }
  }

  func stopStemSourcePreview() {
    guard let dialog = stemSplit else { return }
    dialog.sourcePreview.shutDown()
    dialog.isPreviewingSource = false
  }

  /// Splits the region’s recording into four or six stems,
  /// each on a new track in a folder stack below. Returns the work, for tests to wait on.
  @discardableResult
  func startStemSplit() -> Task<Void, Never>? {
    // Once only, as Bounce in Place: a second press would split again.
    guard let dialog = stemSplit, dialog.task == nil, let region = project.region(withID: dialog.regionID), case .audio(let content) = region.content,
      let file = project.audioFiles.first(where: { $0.id == content.fileID }), let url = document.url(for: file)
    else { return nil }
    guard let range = StemSplitModel.sourcePreviewRange(region: region, file: file, url: url, tempoMap: project.tempoMap) else {
      errorMessage = "The selected audio has no playable frames."
      closeStemSplit()
      return nil
    }
    dialog.sourcePreviewRange = range
    let mutesOriginal = dialog.mutesOriginal
    let muteVocals = dialog.muteVocals
    let modelURL = dialog.modelURL
    let originalTempo = project.tempoMap
    let trackName = project.tracks.first { $0.regions.contains { $0.id == region.id } }?.name ?? region.name
    dialog.progress = 0
    let task = Task { [weak self, weak dialog, document] in
      let folder = FileManager.default.temporaryDirectory.appending(path: "Stems \(UUID().uuidString)", directoryHint: .isDirectory)
      defer { try? FileManager.default.removeItem(at: folder) }
      do {
        let worker = Task.detached(priority: .userInitiated) {
          try await StemSplitter.split(
            fileAt: range.url, startFrame: range.startFrame, frames: range.frames, model: modelURL, into: folder,
            baseName: region.name
          ) { progress in Task { @MainActor in dialog?.progress = progress } }
        }
        let stems = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        guard let self, let dialog, self.stemSplit === dialog else { return }
        try Task.checkCancellation()
        var staged: [SplitIntoStems.Stem] = []
        for stem in stems {
          let reference = try await document.stageAudio(
            from: stem.url, reservedNames: document.savedAudioFileNames.union(staged.map(\.file.fileName)))
          staged.append(SplitIntoStems.Stem(name: stem.name, file: reference))
        }
        try Task.checkCancellation()
        guard self.stemSplit === dialog, project.region(withID: region.id) == region, project.tempoMap == originalTempo else {
          throw AgentError.notPossible("The audio or timing changed during separation. Split the current region again.")
        }
        let tracks = staged.map { stem in
          var track = self.makeTrack(name: "\(trackName) \(stem.name)", kind: .audio)
          track.channel.isMuted = muteVocals && stem.name.lowercased() == "vocals"
          return track
        }
        let stack = makeTrack(name: "\(region.name) Stems", kind: .aux)
        if perform(SplitIntoStems(region.id, stems: staged, into: tracks, stack: stack, mutesOriginal: mutesOriginal)) {
          dialog.createdTracks = tracks.compactMap { self.project.track(withID: $0.id) }
          selectedTrackID = project.track(withID: stack.id)?.id ?? tracks.first?.id
        }
      } catch is CancellationError {
      } catch {
        self?.errorMessage = "“\(region.name)” couldn’t be split: \(error.localizedDescription)"
      }
      if self?.stemSplit === dialog {
        self?.stopStemSourcePreview()
        self?.stemSplit = nil
      }
    }
    dialog.task = task
    return task
  }
}

/// Chooses the local separation model and shows progress until all stems are ready.
struct StemSplitView: View {
  let model: ProjectWindowModel
  @Bindable var dialog: StemSplitModel

  var body: some View {
    let region = model.project.region(withID: dialog.regionID)
    VStack(alignment: .leading, spacing: 16) {
      Text("Split “\(region?.name ?? "")” into Stems").font(.headline)
      if let progress = dialog.progress {
        VStack(alignment: .leading, spacing: 6) {
          ProgressView(value: progress)
          Text(progress < 0.03 ? "Loading the model…" : "Separating… \(Int(progress * 100)) %")
            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
          Text("Separation runs on this Mac. Longer recordings take more time.")
            .font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: 110)
      } else {
        Picker("Separation", selection: $dialog.sixStems) {
          Text("4 stems").tag(false)
          Text("6 stems").tag(true)
        }
        .pickerStyle(.segmented)
        Text(dialog.sixStems
             ? "Separate drums, bass, vocals, guitar, piano and other sounds on this Mac. Guitar and piano can bleed into other tracks."
             : "Separate drums, bass, vocals and other sounds on this Mac. Each stem gets its own editable track.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Toggle("Mute the original region", isOn: $dialog.mutesOriginal)
          .help("Mutes the region you split, so the stems play instead. Unmute it to compare.")
        Toggle("Mute the vocal track", isOn: $dialog.muteVocals)
        if dialog.modelURL == nil {
          Label("The Stem Splitter's model isn't installed with this copy of the app.", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
            .font(.callout)
        }
      }
      HStack {
        Button {
          model.toggleStemSourcePreview()
        } label: {
          Label(dialog.isPreviewingSource ? "Stop Original" : "Play Original",
                systemImage: dialog.isPreviewingSource ? "stop.fill" : "play.fill")
        }
        .accessibilityIdentifier("stem-source-preview")
        .help("Listen to the source recording without interrupting separation")
        .disabled(dialog.sourcePreviewRange == nil)
        Spacer()
        Button("Cancel", role: .cancel) { model.closeStemSplit() }
          .keyboardShortcut(.cancelAction)
        if dialog.progress == nil {
          Button("Split") { model.startStemSplit() }
            .keyboardShortcut(.defaultAction)
            .disabled(dialog.modelURL == nil)
        }
      }
    }
    .padding(20)
    .frame(width: 420)
    .accessibilityIdentifier("stem-split")
  }
}

#Preview("Stem Splitter") {
  StemSplitPreview()
}

/// Keeps the window model alive: the dialog refers to it without owning it.
private struct StemSplitPreview: View {
  @State private var window: ProjectWindowModel = {
    let file = AudioFileReference(fileName: "Band Take.wav", sampleRate: 48_000, channelCount: 2, frameCount: 48_000 * 180)
    let region = Region(name: "Band Take", start: .zero, length: .quarterNotes(360), content: .audio(AudioRegionContent(fileID: file.id)))
    let window = ProjectWindowModel(document: CadenceDocument(project: Project(tracks: [Track(name: "Band", kind: .audio, regions: [region])], audioFiles: [file])))
    window.stemSplit = StemSplitModel(regionID: region.id)
    return window
  }()

  var body: some View {
    if let dialog = window.stemSplit {
      StemSplitView(model: window, dialog: dialog)
    }
  }
}
