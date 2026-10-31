import AppKit
import KumoLogic
import SwiftUI

@main
struct KumoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

  var body: some Scene {
    MenuBarExtra {
      PanelView(runtime: appDelegate.runtime)
    } label: {
      MenuBarIcon(state: appDelegate.runtime.menuBarState)
    }
    .menuBarExtraStyle(.window)
  }
}

enum KumoImages {
  static var menuBar: NSImage {
    NSImage(named: "KumoMenuTemplate")
      ?? NSImage(systemSymbolName: "cloud", accessibilityDescription: "Kumo")
      ?? NSImage()
  }
}

/// The menu bar icon carries the same precedence as the panel's status model:
/// an error dot, a warning dot, the grey paused dot, or nothing.
struct MenuBarIcon: View {
  let state: MenuBarState

  var body: some View {
    Image(nsImage: KumoImages.menuBar)
      .accessibilityLabel(Text("Kumo"))
      .overlay(alignment: .bottomTrailing) {
        if let dotColor {
          Circle()
            .fill(dotColor)
            .frame(width: 5, height: 5)
            .offset(x: 1, y: 1)
        }
      }
  }

  private var dotColor: Color? {
    switch state {
    case .error: return .red
    case .warning: return .orange
    case .paused: return .gray
    case .normal: return nil
    }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let runtime = AppRuntime()

  func applicationDidFinishLaunching(_ notification: Notification) {
    runtime.start()
  }
}
