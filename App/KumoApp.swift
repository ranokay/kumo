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
      MenuBarIcon(runtime: appDelegate.runtime)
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

  /// The status item draws one image, not a SwiftUI overlay. Normal stays a
  /// template image so the menu bar tints it, including its open highlight.
  /// A dot state needs colours, so its glyph is recoloured with the dynamic
  /// label colour while the status item draws it, not with Kumo's Appearance.
  static func menuBarIcon(for state: MenuBarState) -> NSImage {
    guard let dotColor = dotColor(for: state) else {
      return menuBar
    }
    let size = NSSize(width: 18, height: 18)
    let image = NSImage(size: size, flipped: false) { rect in
      menuBar.draw(in: rect)
      NSColor.labelColor.set()
      rect.fill(using: .sourceIn)
      dotColor.setFill()
      NSBezierPath(
        ovalIn: NSRect(x: 12, y: 1, width: 5, height: 5)
      ).fill()
      return true
    }
    image.isTemplate = false
    return image
  }

  private static func dotColor(for state: MenuBarState) -> NSColor? {
    switch state {
    case .error: return .systemRed
    case .warning: return .systemOrange
    case .paused: return .systemGray
    case .normal: return nil
    }
  }
}

/// The label observes the runtime, so every status change redraws the menu bar
/// image. A plain `AppDelegate` would never publish and the icon would stay at
/// its launch state.
struct MenuBarIcon: View {
  @ObservedObject var runtime: AppRuntime

  var body: some View {
    Image(nsImage: KumoImages.menuBarIcon(for: runtime.menuBarState))
      .accessibilityLabel(Text("Kumo"))
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let runtime = AppRuntime()

  func applicationDidFinishLaunching(_ notification: Notification) {
    runtime.start()
  }

  func applicationWillTerminate(_ notification: Notification) {
    runtime.shutdown()
  }

  /// A menu-bar app has no Quit menu item to answer, so an Apple Event quit
  /// must terminate it directly. It leaves the SDK's transfer cache on disk so
  /// uploads resume on the next start.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    .terminateNow
  }
}
