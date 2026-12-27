import SwiftUI
import CadenceCore

/// A selection is valid only for the current search. Never let an AI supply a URL or file path.
struct ProducerAudioHit: Identifiable, Equatable {
  let id: String
  let title: String
  let artist: String
  let online: Bool

  init?(_ value: AgentValue, online: Bool) {
    guard let id = value["id"]?.stringValue, !id.isEmpty, let title = value["title"]?.stringValue else { return nil }
    self.id = id
    self.title = title
    artist = value["artist"]?.stringValue ?? ""
    self.online = online
  }

  var command: ProducerCommand {
    ProducerCommand(name: online ? "import_public_audio" : "import_local_music", arguments: ["id": .string(id)])
  }
}

struct ProducerAudioSearch: View {
  let model: ProjectWindowModel
  @Binding var showing: Bool
  @State private var online = false
  @State private var query = ""
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Find audio").font(Theme.font(15, weight: .semibold))
      Picker("Search in", selection: $online) {
        Text("Music on this Mac").tag(false)
        Text("Online · CC0").tag(true)
      }.pickerStyle(.segmented).labelsHidden()
      TextField(online ? "Search for field recordings, loops…" : "Song title or artist", text: $query)
        .textFieldStyle(.roundedBorder).focused($focused).onSubmit(search)
      Text(online
        ? "Sends your search to Internet Archive. Choose a recording marked CC0 to download it."
        : "Searches downloaded, unprotected audio in your Music library. Streaming-only songs aren’t available.")
        .font(Theme.font(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel") { showing = false }.keyboardShortcut(.cancelAction)
        Button("Search", action: search).buttonStyle(.borderedProminent).disabled(!ready)
      }
    }
    .frame(width: 314).padding(16)
    .onAppear { focused = true }
  }

  private var ready: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).count >= (online ? 2 : 1) }

  private func search() {
    guard ready else { return }
    showing = false
    model.assistant.draft = (online ? "Search CC0 for " : "Search Music for ") + query
    model.assistant.send(in: model)
  }
}

struct ProducerAudioHits: View {
  let model: ProjectWindowModel

  var body: some View {
    let assistant = model.assistant
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(assistant.audioHits.enumerated()), id: \.element.id) { index, hit in
        HStack(spacing: 8) {
          Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
          VStack(alignment: .leading, spacing: 2) {
            Text(hit.title).font(Theme.font(12, weight: .semibold)).lineLimit(2)
            Text([hit.artist, hit.online ? "CC0 1.0" : "Music"].filter { !$0.isEmpty }.joined(separator: " · "))
              .font(Theme.font(10)).foregroundStyle(Theme.secondaryText).lineLimit(1)
          }
          Spacer(minLength: 0)
          Button(hit.online ? "Download" : "Import") { assistant.importHit(hit, in: model) }
            .controlSize(.small).help("Add “\(hit.title)” to a new audio track")
        }.padding(9).background(Theme.header, in: .rect(cornerRadius: 8))
      }
    }.disabled(assistant.isResponding || assistant.pending != nil)
  }
}
