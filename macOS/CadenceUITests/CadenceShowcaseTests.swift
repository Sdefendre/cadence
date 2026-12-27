//
//  CadenceShowcaseTests.swift
//  CadenceUITests
//
//  Product screenshots generated entirely from the debug-only ManualDemo fixture.
//  They never open a user document, connect to a model provider, or use a network service.
//

import AppKit
import XCTest

final class CadenceShowcaseTests: XCTestCase {
  private struct Scene {
    let argument: String
    let filename: String
    let requiredElement: String
  }

  private let scenes = [
    // Synthetic audio tracks, a visible arrangement and the mixer make this the hero view.
    Scene(argument: "overview", filename: "cadence-workstation", requiredElement: "mixer"),
    // The same self-contained song, selected in the piano editor.
    Scene(argument: "piano-roll", filename: "cadence-piano-roll", requiredElement: "piano-roll-notes"),
    // Record-enabled synthetic tracks make the recording workflow visible without recording.
    Scene(argument: "record-armed", filename: "cadence-record-ready", requiredElement: "track-header"),
  ]

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  /// Attach three clean app-window pictures to the xcresult and also write PNG copies to
  /// `$TMPDIR/CadenceShowcase`. The destination can be overridden with `SHOWCASE_SHOTS_DIR`.
  @MainActor
  func testCaptureShowcase() throws {
    for scene in scenes {
      try capture(scene)
    }
  }

  @MainActor
  private func capture(_ scene: Scene) throws {
    let app = XCUIApplication()
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES",
      "-TrackHeaderWidth", "280",
      "-CadenceManualScene", scene.argument,
    ]
    app.launch()
    defer { app.terminate() }

    // A document app can initially show macOS's open panel. The debug fixture builds a new,
    // deterministic demo document after Command-N.
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey("n", modifierFlags: .command)

    let window = app.windows["manual-ready"]
    XCTAssertTrue(window.waitForExistence(timeout: 60), "\(scene.filename) did not finish preparing")
    XCTAssertTrue(window.descendants(matching: .any)["assistant"].waitForExistence(timeout: 10), "AI Producer should be visible")
    XCTAssertTrue(window.descendants(matching: .any)[scene.requiredElement].waitForExistence(timeout: 10), "Required scene control is visible")

    // Keep macOS hover help out of the product picture.
    window.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.98)).hover()
    Thread.sleep(forTimeInterval: 1)

    let image = window.screenshot().image
    let attachment = XCTAttachment(image: image)
    attachment.name = scene.filename
    attachment.lifetime = .keepAlways
    add(attachment)
    try writePNG(image, named: scene.filename)
  }

  private func writePNG(_ image: NSImage, named name: String) throws {
    guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:])
    else {
      throw CocoaError(.fileWriteUnknown)
    }
    let configured = ProcessInfo.processInfo.environment["SHOWCASE_SHOTS_DIR"]
    let directory = configured.map(URL.init(fileURLWithPath:))
      ?? FileManager.default.temporaryDirectory.appending(path: "CadenceShowcase", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "\(name).png")
    try png.write(to: file)
    print("SHOWCASESHOT \(name): \(file.path)")
  }
}
