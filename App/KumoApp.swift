import AppKit
import KumoLogic
import KumoMega
import SwiftUI
import os

@main
struct KumoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

  var body: some Scene {
    MenuBarExtra {
      PanelView(runtime: appDelegate.runtime)
    } label: {
      Image(nsImage: KumoImages.menuBar)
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

struct PanelView: View {
  let runtime: AppRuntime

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(runtime.displayName)
        .font(.headline)
      Text(runtime.status)
        .font(.caption)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
      Divider()
      Button("Quit \(runtime.displayName)") {
        NSApplication.shared.terminate(nil)
      }
      .keyboardShortcut("q")
    }
    .padding(12)
    .frame(width: 360, alignment: .leading)
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let runtime = AppRuntime()

  func applicationDidFinishLaunching(_ notification: Notification) {
    runtime.start()
  }
}

@MainActor
final class AppRuntime {
  private(set) var displayName =
    (Bundle.main.object(forInfoDictionaryKey: "KumoDisplayName") as? String) ?? "Kumo"
  private(set) var status = "Starting"

  private let logger = Logger(subsystem: Variant.logSubsystem(), category: "app")
  private var answerServer: AnswerServer?

  func start() {
    let process = ProcessInfo.processInfo
    logger.info(
      "app pid=\(process.processIdentifier, privacy: .public) home=\(NSHomeDirectory(), privacy: .public) bundle=\(Bundle.main.bundleIdentifier ?? "?", privacy: .public) mega=\(KumoMegaClient.userAgent(), privacy: .public)"
    )

    do {
      let variant = try Variant.current()
      logger.info(
        "app group=\(variant.containerURL.path, privacy: .public) socket=\(variant.socketURL.path, privacy: .public) pid=\(process.processIdentifier, privacy: .public)"
      )
      let answerText = "\(displayName) answered from pid \(process.processIdentifier)"
      #if KUMO_DEV
        let logger = self.logger
        let containerCheck: (@Sendable () -> Void)? = {
          ContainerCheck(variant: variant, logger: logger).recordAnswer()
        }
      #else
        let containerCheck: (@Sendable () -> Void)? = nil
      #endif
      answerServer = try AnswerServer(
        variant: variant,
        answerText: answerText,
        logger: logger,
        onRequest: containerCheck
      )
      status = "Answering on \(variant.socketURL.path)"
      logger.info(
        "app listening socket=\(variant.socketURL.path, privacy: .public) pid=\(process.processIdentifier, privacy: .public)"
      )
    } catch {
      status = "Socket unavailable: \(error)"
      logger.error(
        "app failed to start the answer server pid=\(process.processIdentifier, privacy: .public) error=\(String(describing: error), privacy: .public)"
      )
    }

    #if KUMO_DEV
      Task {
        await DebugDrive(logger: logger).start(arguments: process.arguments)
      }
    #endif
  }
}
