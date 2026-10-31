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

  /// The status item draws one image, not a SwiftUI overlay. The dot is part of
  /// the bitmap so the menu bar shows the error, warning or paused state.
  static func menuBarIcon(for state: MenuBarState, colorScheme: ColorScheme) -> NSImage {
    let size = NSSize(width: 18, height: 18)
    let image = NSImage(size: size, flipped: false) { rect in
      menuBar.draw(in: rect)
      let glyphColor = colorScheme == .dark ? NSColor.white : NSColor.black
      glyphColor.set()
      rect.fill(using: .sourceIn)
      if let dotColor = dotColor(for: state) {
        dotColor.setFill()
        NSBezierPath(
          ovalIn: NSRect(x: 12, y: 1, width: 5, height: 5)
        ).fill()
      }
      return true
    }
    // The colors are the point: a template image would draw the dot in the
    // menu bar's own tint.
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
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Image(
      nsImage: KumoImages.menuBarIcon(
        for: runtime.menuBarState,
        colorScheme: colorScheme
      )
    )
    .accessibilityLabel(Text("Kumo"))
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let runtime = AppRuntime()

  func applicationDidFinishLaunching(_ notification: Notification) {
    runtime.start()
  }
}
