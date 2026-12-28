import CadenceCore
import SwiftUI

/// Each project owns its own Producer conversation and pending command batch.
struct AssistantView: View {
  let model: ProjectWindowModel
  @AppStorage("ProducerWidth") private var width = 332.0
  @GestureState private var drag: CGFloat = 0
  @State private var browsing = false

  var body: some View {
    let assistant = model.assistant
    VStack(spacing: 0) {
      HStack(spacing: 9) {
        Image(systemName: "sparkles").foregroundStyle(Theme.agent)
        Text("AI Producer").font(Theme.font(13, weight: .semibold))
        Spacer()
        Button("Studio tools", systemImage: "slider.horizontal.3") { browsing.toggle() }
          .help("Browse studio tools")
          .popover(isPresented: $browsing) {
            ProducerTools(assistant: assistant, browsing: $browsing)
          }
        Button("New conversation", systemImage: "square.and.pencil") { assistant.clear() }
          .disabled(assistant.isResponding || assistant.messages.isEmpty)
          .help("New conversation")
        Button("Hide AI Producer", systemImage: "xmark") { model.isAssistantVisible = false }
          .help("Hide AI Producer  ⌃⌘A")
      }
      .buttonStyle(.plain).labelStyle(.iconOnly)
      .padding(.horizontal, 14)
      .frame(height: 42)
      Divider()
      AssistantConversation(model: model, assistant: assistant)
      if let proposal = assistant.pending {
        VStack(alignment: .leading, spacing: 8) {
          ScrollView {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(proposal.commands.indices, id: \.self) { index in
                let command = proposal.commands[index]
                Text(command.title).font(.headline)
                Text(AgentValue.object(command.arguments).jsonString)
                  .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }.frame(maxHeight: 140)
          HStack {
            Button("Discard") { assistant.pending = nil }
            Spacer()
            Button("Apply") { assistant.apply(in: model) }.buttonStyle(.borderedProminent)
          }
        }.padding(12).background(Theme.header)
      }
      AssistantInput(model: model, assistant: assistant)
    }
    .frame(width: min(max(width - drag, 274), 510))
    .background(Color(hex: 0x202024))
    .overlay(alignment: .leading) {
      Color.clear.frame(width: 6).contentShape(.rect).pointerStyle(.columnResize)
        .gesture(DragGesture(coordinateSpace: .global)
          .updating($drag) { value, state, _ in state = value.translation.width }
          .onEnded { width = min(max(width - $0.translation.width, 274), 510) })
        .onTapGesture(count: 2) { width = 332 }
        .accessibilityLabel("Resize AI Producer")
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("AI Producer")
    .accessibilityIdentifier("assistant")
  }
}

private struct AssistantConversation: View {
  let model: ProjectWindowModel
  let assistant: AssistantModel

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          if assistant.messages.isEmpty {
            AssistantWelcome(model: model, assistant: assistant)
          }
          ForEach(assistant.messages) { message in
            AssistantBubble(message: message)
              .id(message.id)
          }
          if !assistant.audioHits.isEmpty { ProducerAudioHits(model: model) }
          if assistant.isResponding {
            AssistantWorking(action: assistant.currentAction)
              .id("working")
          }
        }
        .padding(14)
      }
      .onChange(of: assistant.messages.count) {
        withAnimation { proxy.scrollTo(assistant.messages.last?.id, anchor: .bottom) }
      }
      .onChange(of: assistant.isResponding) {
        if assistant.isResponding { withAnimation { proxy.scrollTo("working", anchor: .bottom) } }
      }
    }
    .frame(maxHeight: .infinity)
  }
}

private struct AssistantWelcome: View {
  let model: ProjectWindowModel
  let assistant: AssistantModel

  private var suggestions: [(String, String)] {
    let tracks = model.project.tracks
    var prompts: [(String, String)] = []
    if let vocal = tracks.first(where: { $0.name.lowercased().hasSuffix("vocals") }) {
      prompts.append(("mic", vocal.channel.isMuted ? "Unmute vocals" : "Mute vocals"))
    } else if model.stemSplitTarget != nil || model.project.audioFiles.count == 1 {
      prompts.append(("waveform", "Split into stems and mute vocals"))
    } else if model.project.audioFiles.isEmpty {
      prompts.append(("plus", "Import audio"))
    }
    if let drums = tracks.first(where: { $0.name.lowercased().hasSuffix("drums") }) {
      prompts.append(("headphones", drums.channel.isSoloed ? "Unsolo drums" : "Solo drums"))
    } else {
      prompts.append(("metronome", "Set the tempo to 96 BPM"))
    }
    prompts.append(("slider.vertical.3", model.bottomPane == .mixer ? "Hide mixer" : "Show mixer"))
    return prompts
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Image(systemName: "waveform")
        .font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.agent)
      Text("What would you like to change?")
        .font(Theme.font(18, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
      VStack(spacing: 6) {
        ForEach(suggestions, id: \.1) { symbol, text in
          Button {
            assistant.draft = text
            assistant.send(in: model)
          } label: {
            HStack(spacing: 10) {
              Image(systemName: symbol).foregroundStyle(Theme.agent).frame(width: 16)
              Text(text).multilineTextAlignment(.leading)
              Spacer()
              Image(systemName: "arrow.up.right").foregroundStyle(Theme.secondaryText)
            }
            .font(Theme.font(12)).padding(11)
            .background(Theme.header, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
          }
          .buttonStyle(.plain)
        }
      }
    }.padding(.top, 16)
  }
}

private struct AssistantBubble: View {
  let message: AssistantModel.Message

  var body: some View {
    let isPerson = message.role == .person
    VStack(alignment: isPerson ? .trailing : .leading, spacing: 4) {
      Text(message.text)
        .font(Theme.font(13))
        .textSelection(.enabled)
        .foregroundStyle(message.role == .problem ? Theme.secondaryText : Theme.text)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isPerson ? Color(hex: 0x514279) : Theme.raised, in: .rect(cornerRadius: 10))
      if !message.actions.isEmpty {
        Label(message.actions.joined(separator: ", "), systemImage: "checkmark.circle")
          .font(Theme.font(10))
          .foregroundStyle(Theme.agent)
          .padding(.horizontal, 4)
          .accessibilityLabel("Changed: \(message.actions.joined(separator: ", "))")
      }
    }
    .frame(maxWidth: .infinity, alignment: isPerson ? .trailing : .leading)
    .padding(isPerson ? .leading : .trailing, 30)
  }
}

private struct AssistantWorking: View {
  let action: String?

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "sparkles")
        .foregroundStyle(Theme.agent)
        .symbolEffect(.pulse)
      Text(action.map { "\($0)…" } ?? "Thinking…")
        .font(Theme.font(11))
        .foregroundStyle(Theme.secondaryText)
    }
    .padding(.horizontal, 4)
  }
}

private struct AssistantInput: View {
  let model: ProjectWindowModel
  @Bindable var assistant: AssistantModel
  @State private var settings = false
  @State private var searching = false
  @FocusState private var composing: Bool

  private func send() {
    assistant.send(in: model)
    composing = false
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if let track = model.selectedTrack {
        Label(model.selectedTrackIDs.count > 1 ? "\(model.selectedTrackIDs.count) tracks selected" : track.name,
              systemImage: "scope")
          .lineLimit(1).font(Theme.font(11)).foregroundStyle(Theme.secondaryText)
          .help("Current track selection")
      }
      VStack(alignment: .leading, spacing: 10) {
        TextField("Ask Cadence…", text: $assistant.draft, axis: .vertical)
          .textFieldStyle(.plain).font(Theme.font(13))
          .lineLimit(2...6).focused($composing)
          .onSubmit { send() }
          .onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            send()
            return .handled
          }
          .accessibilityIdentifier("assistant-field")
        HStack(spacing: 9) {
          Button("Import audio", systemImage: "paperclip") { model.activeImporter = .audio }
            .labelStyle(.iconOnly).help("Import audio into the project")
          Button("Find audio", systemImage: "magnifyingglass") { searching.toggle() }
            .labelStyle(.iconOnly).help("Search Music or find CC0 audio online")
            .disabled(assistant.isResponding || assistant.pending != nil)
            .popover(isPresented: $searching) { ProducerAudioSearch(model: model, showing: $searching) }
          Button { settings.toggle() } label: {
            HStack(spacing: 4) {
              Text(assistant.selection.title).lineLimit(1)
              Image(systemName: "chevron.down").font(Theme.font(9))
            }.font(Theme.font(11, weight: .medium))
          }
          .help("Producer model and API settings")
          .disabled(assistant.isResponding || assistant.pending != nil)
          .popover(isPresented: $settings) { ProviderOptions(assistant: assistant) }
          Spacer()
          if assistant.isResponding {
            Button("Stop", systemImage: "stop.circle.fill") { assistant.stop() }
              .font(.system(size: 25)).foregroundStyle(Theme.agent).labelStyle(.iconOnly)
          } else {
            Button("Send", systemImage: "arrow.up.circle.fill", action: send)
              .font(.system(size: 25)).foregroundStyle(Theme.agent).labelStyle(.iconOnly)
              .disabled(assistant.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || assistant.pending != nil)
              .help("Send  ↩")
          }
        }.buttonStyle(.plain)
      }
      .padding(11)
      .background(Theme.header, in: .rect(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(composing ? Theme.agent.opacity(0.85) : Theme.raisedHover))
    }.padding(14)
  }
}

private struct ProviderOptions: View {
  @Bindable var assistant: AssistantModel
  @State private var startup = ProducerSelection.load()
  @State private var status = ""
  @State private var isChecking = false

  private var provider: ProducerProvider { assistant.provider }
  private var hasSavedKey: Bool {
    (try? ProducerCredentials.read(provider).isEmpty) == false
  }
  private var canRefreshModels: Bool {
    provider == .qwen || provider == .openRouter || provider == .openAI || provider == .grok
  }

  private func checkChatGPT() {
    isChecking = true
    status = "Checking ChatGPT sign-in…"
    Task {
      do {
        try await ProducerChatGPT.checkLogin()
        status = "ChatGPT is connected. Cadence uses your Codex subscription."
      } catch {
        status = error.localizedDescription
      }
      isChecking = false
    }
  }

  private func saveKey() {
    do {
      try ProducerCredentials.save(assistant.apiKey, for: provider)
      assistant.apiKey = ""
      status = "Saved in Cadence’s private local settings."
    } catch {
      status = error.localizedDescription
    }
  }

  private func refreshModels() {
    let chosen = provider
    let connection = assistant.connection
    isChecking = true
    status = "Getting available models…"
    Task {
      do {
        let models = try await connection.configured().listModels()
        guard assistant.provider == chosen else { return }
        assistant.discovered[chosen] = models
        status = models.isEmpty ? "No models were returned." : "Found \(models.count) models."
      } catch {
        status = error.localizedDescription
      }
      isChecking = false
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Picker("Model provider", selection: $assistant.provider) {
        ForEach(ProducerProvider.allCases) { provider in Text(provider.rawValue).tag(provider) }
      }
      .disabled(isChecking)
      .onChange(of: provider) { status = "" }
      if provider == .apple {
        Text(assistant.unavailableReason ?? "Apple Intelligence runs on this Mac. Studio commands also work offline.")
      } else if provider == .chatGPT {
        Text("Sends your prompt and song details to Codex using your ChatGPT subscription. Plan limits apply. No API billing fallback.")
        TextField("Model override, optional", text: $assistant.modelName)
        Button("Check ChatGPT connection", systemImage: "checkmark.icloud") { checkChatGPT() }
          .disabled(isChecking)
      } else {
        TextField("Model ID", text: $assistant.modelName)
          .disabled(isChecking)
        Menu("Choose a model") {
          ForEach(provider.presets + (assistant.discovered[provider] ?? []).filter { !provider.presets.contains($0) }, id: \.self) { model in
            Button(model) { assistant.modelName = model }
          }
        }
        .disabled(isChecking)
        if let variable = assistant.provider.keyVariable {
          SecureField("API key", text: $assistant.apiKey)
            .disabled(isChecking)
          HStack {
            Button("Save key on this Mac", systemImage: "lock.fill") { saveKey() }
              .disabled(isChecking || assistant.apiKey.isEmpty)
            if hasSavedKey {
              Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.agent)
            }
          }
          Text("Use a session key, \(variable), or a saved key. Saved keys are plaintext files readable by your Mac account. API charges may apply.")
        } else {
          Text("Connects to your local Qwen server on port 8080. It never leaves this Mac.")
        }
        if canRefreshModels {
          Button("Refresh models", systemImage: "arrow.clockwise") { refreshModels() }
            .disabled(isChecking)
        }
        if provider != .qwen {
          Text("Shares your prompt and project metadata for reviewable edits. Audio stays on this Mac.")
        }
      }
      Divider()
      if assistant.selection == startup {
        Label("Default for new windows", systemImage: "checkmark.circle.fill")
          .foregroundStyle(Theme.agent)
      } else {
        Button("Make Default") {
          let selection = assistant.selection
          selection.save()
          startup = selection
        }
        .disabled(isChecking || !assistant.selection.isValid)
        .help("Start every new project window with this provider and model on this Mac.")
      }
      if isChecking {
        HStack(spacing: 7) {
          ProgressView().controlSize(.small)
          Text(status)
        }.foregroundStyle(Theme.secondaryText)
      } else if !status.isEmpty {
        Text(status).foregroundStyle(Theme.secondaryText)
      }
    }
    .font(Theme.font(12)).fixedSize(horizontal: false, vertical: true)
    .frame(width: 315).padding(16)
  }
}

#Preview("AI Producer") {
  AssistantView(model: ProjectWindowModel(document: CadenceDocument())).frame(height: 620)
}
