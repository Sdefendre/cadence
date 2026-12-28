// Capture the actual project view using an isolated window and the built-in demo.
// This path neither reads the desktop nor requires macOS UI automation access.
#if DEBUG
import AppKit
import CadenceCore
import CadenceEngine
import SwiftUI
import Testing
@testable import Cadence

@MainActor
@Suite(.serialized)
struct ShowcaseRenderTests {
  @Test func renderWorkstationAndPianoRoll() async throws {
    for (scene, fileName) in [
      (ManualDemo.Scene.overview, "cadence-workstation"), (.pianoRoll, "cadence-piano-roll"),
      (.overview, "cadence-stems")
    ] {
      let model = ProjectWindowModel(document: CadenceDocument(project: Project()))
      let size = CGSize(width: 1920, height: 1200)
      let originalWidth = model.headerWidth
      defer { model.headerWidth = originalWidth }
      model.headerWidth = 302
      let content = ProjectWindow(model: model)
        .environment(\.colorScheme, .dark)
        .frame(width: size.width, height: size.height)
      let host = NSHostingView(rootView: content)
      host.frame = CGRect(origin: .zero, size: size)
      let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: .darkAqua)
      window.title = "After Hours"
      window.isReleasedWhenClosed = false
      window.contentView = host
      defer {
        window.contentView = nil
        window.close()
        model.engine.shutDown()
      }
      host.layoutSubtreeIfNeeded()
      await ManualDemo.setUp(model, for: scene)
      try #require(model.errorMessage == nil)
      if fileName == "cadence-stems" {
        try await showSeparatedDemo(model)
      } else if scene == .overview {
        model.bottomPane = nil
        model.paneHeights[.mixer] = 610
        model.assistant.draft = "Mute vocals"
        model.assistant.send(in: model)
        while model.assistant.isResponding { try await Task.sleep(for: .milliseconds(15)) }
        #expect(model.project.tracks.first { $0.name == "Vocals" }?.channel.isMuted == true)
        model.assistant.draft = "Show mixer"
        model.assistant.send(in: model)
        while model.assistant.isResponding { try await Task.sleep(for: .milliseconds(15)) }
        #expect(model.bottomPane == .mixer)
      } else {
        #expect(model.isEditorVisible)
      }
      #expect(model.isAssistantVisible)
      for _ in 0..<8 {
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(90))
      }
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let png = try #require(bitmap.representation(using: .png, properties: [:]))
      #expect(png.count > 100_000)
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CadenceShowcase")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let destination = folder.appendingPathComponent(fileName + ".png")
      try png.write(to: destination, options: .atomic)
      print("SHOWCASESHOT \(fileName): \(destination.path)")
    }
  }

  /// Render the built-in demo only. This is the same import, local AI shortcut and
  /// six-source separation a user would run, with no network or personal recordings.
  private func showSeparatedDemo(_ model: ProjectWindowModel) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "After Hours.wav")
    let bouncer = ProjectBouncer(project: model.project) { [weak document = model.document] file in document?.url(for: file) }
    let settings = BounceSettings(format: .wav, bitDepth: .twentyFour, sampleRate: 44_100, includeTail: false)
    _ = try await bouncer.bounce(.zero..<Tick.quarterNotes(32), settings: settings, to: url)
    model.document.editor.load(Project())
    model.projectDidChange()
    model.bottomPane = nil
    model.pointsPerQuarterNote = 28
    model.trackHeight = 92
    try await model.addLibraryTrack(url, action: "Import")
    for prompt in ["Split into six stems and mute vocals", "Switch to all stems", "Switch to instrumental"] {
      let shortcut = try ProducerCommand.parse(prompt, in: model)
      try #require(shortcut != nil)
      model.assistant.draft = prompt
      model.assistant.send(in: model)
      while model.assistant.isResponding { try await Task.sleep(for: .milliseconds(50)) }
      try #require(model.assistant.messages.last?.role == .assistant)
    }
    let source = try #require(model.stemComparisonTarget)
    #expect(CompareStemMix.currentMode(for: source, in: model.project) == .instrumental)
    #expect(model.project.audioFiles.count == 7)
  }
}
#endif
