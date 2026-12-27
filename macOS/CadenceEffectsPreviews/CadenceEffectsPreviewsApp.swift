//
//  CadenceEffectsPreviewsApp.swift
//  CadenceEffectsPreviews
//

import SwiftUI

/// Hosts SwiftUI previews of the Cadence plug-ins' windows, which their Audio Unit extension
/// can't (make this the active scheme to preview them). It builds the extension's code too.
@main
struct CadenceEffectsPreviewsApp: App {
  var body: some Scene {
    WindowGroup {
      ContentView()
    }
    .defaultSize(width: 1180, height: 560)
  }
}
