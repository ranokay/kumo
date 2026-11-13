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
  private var isTerminating = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    runtime.start()
  }

  /// Every quit, from the panel, the debug socket or an Apple Event, waits
  /// here until each Account's engine has committed its SDK transfer cache, so
  /// an unfinished upload resumes on the next start from where it stopped.
  ///
  /// The wait runs off the main actor and answers through the run loop, never
  /// through the main dispatch queue. AppKit waits for the answer in a nested
  /// run loop, and when the quit itself started in a block on that queue, as
  /// the debug socket's does, the queue is not drained until the block
  /// returns: a main-actor task that was to answer never ran, and Kumo Dev kept
  /// uploading instead of quitting (UPLOAD-18,
  /// `build/live/2026-11-11T20-15-12Z-live`).
  func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
    guard !isTerminating else { return .terminateLater }
    isTerminating = true
    let shutdowns = runtime.takeEngineShutdowns()
    let logger = runtime.logger
    Task.detached {
      await EngineShutdown.run(shutdowns) {
        logger.error("app shutdown is still committing SDK caches after 15 seconds")
      }
      // The live suite reads this line as proof that the quit was clean. The
      // process exits right after the reply, so the queued lines go first.
      logger.info("app shut down every engine", .count(shutdowns.count))
      logger.flush()
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
        MainActor.assumeIsolated {
          NSApp.reply(toApplicationShouldTerminate: true)
        }
      }
      CFRunLoopWakeUp(CFRunLoopGetMain())
    }
    return .terminateLater
  }
}
