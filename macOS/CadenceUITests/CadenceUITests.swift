//
//  CadenceUITests.swift
//  CadenceUITests
//
//  Created by John Forde on 21/10/2026.
//

import XCTest

final class CadenceUITests: XCTestCase {

  @MainActor
  func testProducerCanOpenMixerAndFindAudio() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
    app.launch()
    defer { app.terminate() }
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey("n", modifierFlags: .command)
    let sidebar = app.descendants(matching: .any)["assistant"].firstMatch
    XCTAssertTrue(sidebar.waitForExistence(timeout: 15))
    let show = sidebar.buttons["Show mixer"]
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    show.click()
    XCTAssertTrue(app.descendants(matching: .any)["mixer"].firstMatch.waitForExistence(timeout: 5))
    sidebar.buttons["Find audio"].click()
    XCTAssertTrue(app.staticTexts["Find audio"].firstMatch.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
  }

  @MainActor
  func testLaunchPerformance() throws {
    // This measures how long it takes to launch your application.
    measure(metrics: [XCTApplicationLaunchMetric()]) {
      XCUIApplication().launch()
    }
  }
}
