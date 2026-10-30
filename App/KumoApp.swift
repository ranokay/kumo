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
  @ObservedObject var runtime: AppRuntime

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(runtime.displayName)
        .font(.headline)
      Text(runtime.status)
        .font(.caption)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
      if runtime.accounts.isEmpty {
        Button("Sign In…") {
          runtime.showSignInWindow()
        }
      }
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
final class AppRuntime: ObservableObject {
  let displayName =
    (Bundle.main.object(forInfoDictionaryKey: "KumoDisplayName") as? String) ?? "Kumo"

  @Published var status = "Starting"
  @Published var accounts: [AccountRecord] = []
  @Published var signInEmail = ""
  @Published var signInPassword = ""
  @Published private(set) var signInError: String?
  @Published private(set) var isSigningIn = false
  @Published private(set) var progressText: String?

  let logger = Logger(subsystem: Variant.logSubsystem(), category: "app")
  let appNap = AppNap()
  private var answerServer: AnswerServer?
  var service: AccountService?
  var signInWindow: SignInWindowController?
  var startupTask: Task<Void, Never>?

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
      startAnswerServer(variant: variant)

      let service = AccountService(variant: variant)
      self.service = service
      accounts = service.accounts()
      logger.info(
        "app accounts=\(self.accounts.count, privacy: .public) pid=\(process.processIdentifier, privacy: .public)"
      )

      if accounts.isEmpty {
        status = "No Account yet"
      } else {
        status = "Resuming \(accounts.count) Account(s)"
        startupTask = Task { await resumeAccounts() }
      }

      AppDebugHooks.start(runtime: self, variant: variant)
      if accounts.isEmpty {
        showSignInWindow()
      }
    } catch {
      status = "Setup failed: \(error)"
      logger.error(
        "app failed to set up pid=\(process.processIdentifier, privacy: .public) error=\(String(describing: error), privacy: .public)"
      )
    }

    #if KUMO_DEV
      Task {
        await DebugDrive(logger: logger).start(arguments: process.arguments)
      }
    #endif
  }

  private func startAnswerServer(variant: Variant) {
    let answerText = "\(displayName) answered from pid \(ProcessInfo.processInfo.processIdentifier)"
    #if KUMO_DEV
      let logger = self.logger
      let containerCheck: (@Sendable () -> Void)? = {
        ContainerCheck(variant: variant, logger: logger).recordAnswer()
      }
    #else
      let containerCheck: (@Sendable () -> Void)? = nil
    #endif
    do {
      answerServer = try AnswerServer(
        variant: variant,
        answerText: answerText,
        logger: logger,
        onRequest: containerCheck
      )
    } catch {
      logger.error(
        "app failed to start the answer server pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public) error=\(String(describing: error), privacy: .public)"
      )
    }
  }

  func showSignInWindow() {
    if signInWindow == nil {
      signInWindow = SignInWindowController(runtime: self)
    }
    signInWindow?.show()
  }

  func signIn() {
    guard let service else {
      signInError = "Kumo could not reach its app group."
      return
    }
    let email = signInEmail.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !email.isEmpty, !signInPassword.isEmpty else {
      signInError = "Enter your MEGA email and password."
      return
    }

    isSigningIn = true
    signInError = nil
    progressText = "Signing in…"
    let password = signInPassword
    let logger = self.logger
    Task {
      do {
        let record = try await service.signIn(
          email: email,
          password: password,
          progress: progressHandler()
        )
        self.accounts = service.accounts()
        self.signInPassword = ""
        self.progressText = nil
        self.isSigningIn = false
        if await service.hasSignedInEngine() {
          self.appNap.begin()
        }
        self.status = "Signed in as \(record.email)"
        self.signInWindow?.close()
        self.signInWindow = nil
        let storeURL = service.variant.storeURL(forDomain: record.domainIdentifier)
        let items = (try? ItemStoreReader(url: storeURL).itemCount()) ?? -1
        logger.info(
          "app signed in domain=\(record.domainIdentifier, privacy: .public) items=\(items, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
      } catch {
        self.signInPassword = ""
        self.progressText = nil
        self.isSigningIn = false
        self.signInError = Self.message(for: error)
        logger.error(
          "app sign-in failed error=\(String(describing: error), privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
      }
    }
  }

  private func resumeAccounts() async {
    guard let service else { return }
    var resumed = 0
    var failed = 0
    for record in accounts {
      do {
        try await service.resume(record, progress: progressHandler())
        resumed += 1
        logger.info(
          "app resumed domain=\(record.domainIdentifier, privacy: .public) handle=\(record.userHandle.hex, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
      } catch {
        failed += 1
        logger.error(
          "app resume failed domain=\(record.domainIdentifier, privacy: .public) error=\(String(describing: error), privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
      }
    }
    progressText = nil
    if await service.hasSignedInEngine() {
      appNap.begin()
    }
    status =
      failed == 0
      ? "Signed in to \(resumed) Account(s)"
      : "\(resumed) Account(s) signed in, \(failed) could not resume"
  }

  private func progressHandler() -> @Sendable (MegaFetchProgress) -> Void {
    { [weak self] progress in
      Task { @MainActor in
        guard let self else { return }
        self.progressText =
          progress.total > 0
          ? "Loading \(progress.loaded) of \(progress.total)…"
          : "Loading…"
        if progress.isComplete {
          self.logger.info(
            "app fetch complete loaded=\(progress.loaded, privacy: .public) total=\(progress.total, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
          )
        }
      }
    }
  }

  private static func message(for error: any Error) -> String {
    guard let mega = error as? MegaError else {
      return String(describing: error)
    }
    switch mega {
    case .invalidCredentials:
      return "MEGA didn't accept that email and password."
    case .sessionExpired:
      return "MEGA ended this Session. Sign in again."
    default:
      return "MEGA failed: \(mega)"
    }
  }
}
