import CadenceCore
import SwiftUI

/// A safe command palette for the Producer. Selecting something only fills the chat field.
/// It never calls a tool itself, so the person can see and adjust the request before Send.
struct ProducerTools: View {
  let assistant: AssistantModel
  @Binding var browsing: Bool
  @State private var search = ""

  private var tools: [AgentTool] {
    AgentToolbox.tools.filter { tool in
      search.isEmpty || "\(tool.title) \(tool.name) \(tool.description)"
        .localizedCaseInsensitiveContains(search)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Studio tools").font(Theme.font(14, weight: .semibold))
      Text("Choose a command to add it to the message. Nothing runs until you send it.")
        .font(Theme.font(11)).foregroundStyle(Theme.secondaryText)
      TextField("Find a tool", text: $search).textFieldStyle(.roundedBorder)
      quickControls
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(tools, id: \.name) { tool in
            ToolRow(tool: tool, insert: insert)
            Divider()
          }
        }
      }
    }
    .frame(width: 330, height: 480)
    .padding(12)
  }

  private var quickControls: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text("Workspace").font(Theme.font(11, weight: .semibold)).foregroundStyle(Theme.secondaryText)
      HStack(spacing: 7) {
        Button("Play") { insert("Play") }
        Button("Stop") { insert("Stop") }
        Button("Undo") { insert("Undo") }
        Menu("Panels") {
          ForEach(StudioPanel.allCases, id: \.rawValue) { panel in
            Button("Show \(panel.displayName)") { insert(ProducerToolDraft.panel(panel, visible: true)) }
            Button("Hide \(panel.displayName)") { insert(ProducerToolDraft.panel(panel, visible: false)) }
          }
        }
        Menu("Commands") {
          ForEach(StudioAction.allCases, id: \.rawValue) { action in
            Button(action.displayName) { insert(ProducerToolDraft.studioAction(action)) }
          }
        }
      }
      .font(Theme.font(11))
    }
  }

  private func insert(_ draft: String) {
    assistant.draft = draft
    browsing = false
  }
}

private struct ToolRow: View {
  let tool: AgentTool
  let insert: (String) -> Void

  var body: some View {
    Button {
      insert(ProducerToolDraft.forTool(tool))
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(tool.title).font(Theme.font(12, weight: .semibold))
          Spacer()
          if tool.isReadOnly { Text("Read").foregroundStyle(Theme.secondaryText) }
          if tool.isDestructive { Text("Undoable").foregroundStyle(Theme.secondaryText) }
        }
        Text(AgentSchemaConversion.firstSentence(of: tool.description))
          .foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
        let required = ProducerToolDraft.requiredFields(for: tool)
        if !required.isEmpty {
          Text("Needs: \(required.joined(separator: ", "))")
            .foregroundStyle(Theme.agent).fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 9)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .font(Theme.font(11))
    .help("Add \(tool.title) to the message")
  }
}

private enum ProducerToolDraft {
  static func panel(_ panel: StudioPanel, visible: Bool) -> String {
    command("set_panel", ["panel": .string(panel.rawValue), "visible": .bool(visible)])
  }

  static func studioAction(_ action: StudioAction) -> String {
    command("studio_action", ["action": .string(action.rawValue)])
  }

  static func forTool(_ tool: AgentTool) -> String {
    // These two have a guided picker above because their choices are important to beginners.
    if tool.name == "studio_action" { return "Choose a command from Studio tools." }
    if tool.name == "set_panel" { return "Choose a panel from Studio tools." }
    if tool.name == "set_tempo" { return "Set the tempo to 100 BPM" }
    let required = requiredFields(for: tool)
    let properties = tool.inputSchema["properties"]?.objectValue ?? [:]
    var arguments: [String: AgentValue] = [:]
    for name in required {
      guard let property = properties[name], let value = safeDefault(for: property) else {
        // There is no honest default for IDs, names, notes or regions. Let an AI interpret a
        // normal-language request instead of inventing a reference that belongs to another song.
        return "I want to \(tool.title.lowercased()). \(AgentSchemaConversion.firstSentence(of: tool.description))"
      }
      arguments[name] = value
    }
    return command(tool.name, arguments)
  }

  static func requiredFields(for tool: AgentTool) -> [String] {
    tool.inputSchema["required"]?.arrayValue?.compactMap(\.stringValue).sorted() ?? []
  }

  private static func safeDefault(for schema: AgentValue) -> AgentValue? {
    if let choice = schema["enum"]?.arrayValue?.first?.stringValue { return .string(choice) }
    let types = schema["type"]?.arrayValue?.compactMap(\.stringValue) ?? [schema["type"]?.stringValue].compactMap { $0 }
    if types.contains("boolean") { return .bool(true) }
    if types.contains("integer") { return .int(1) }
    if types.contains("number") { return .double(0) }
    // A position of 1 is valid. Arrays often require real IDs, so leave those to a natural request.
    if types.contains("string"), schema["description"]?.stringValue?.contains("bar:beat") == true { return .string("1:1") }
    return nil
  }

  private static func command(_ name: String, _ arguments: [String: AgentValue]) -> String {
    "/\(name) \(AgentValue.object(arguments).jsonString)"
  }
}

private extension StudioPanel {
  var displayName: String {
    switch self {
    case .globalTracks: "Global Tracks"
    case .smartControls: "Smart Controls"
    default: rawValue.capitalized
    }
  }
}

private extension StudioAction {
  var displayName: String {
    rawValue.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
  }
}
