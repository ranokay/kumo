import AppKit
import KumoLogic
import KumoMega
import SwiftUI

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

  let logger: KumoLogger
  let appNap: AppNap
  private var answerServer: AnswerServer?
  var service: AccountService?
  var signInWindow: SignInWindowController?
  var startupTask: Task<Void, Never>?
  private var tidyTask: Task<Void, Never>?

  init() {
    let logger = KumoLogger(process: "app")
    self.logger = logger
    self.appNap = AppNap(logger: logger)
  }

  func start() {
    let process = ProcessInfo.processInfo
    logger.info(
      "app started",
      .path(NSHomeDirectory()),
      .identifier(Bundle.main.bundleIdentifier ?? "?"),
      .version(KumoMegaClient.userAgent())
    )

    do {
      let variant = try Variant.current()
      logger.start(directory: variant.logsURL)
      try? LogHousekeeping.tidy(directory: variant.logsURL)
      SDKMegaLogging.install(into: logger)
      startTidyLoop(directory: variant.logsURL)
      logger.info(
        "app found its app group",
        .path(variant.containerURL.path),
        .path(variant.socketURL.path)
      )

      let service = AccountService(variant: variant, logger: logger)
      self.service = service
      accounts = service.accounts()
      logger.info("app loaded its Accounts", .count(self.accounts.count))

      if accounts.isEmpty {
        status = "No Account yet"
      } else {
        status = "Resuming \(accounts.count) Account(s)"
        startupTask = Task { await resumeAccounts() }
      }

      startAnswerServer(variant: variant)
      AppDebugHooks.start(runtime: self, variant: variant)
      if accounts.isEmpty {
        showSignInWindow()
      }
    } catch {
      status = "Setup failed: \(error)"
      logger.error(
        "app failed to set up",
        .error(error)
      )
    }

    #if KUMO_DEV
      Task {
        await DebugDrive(logger: logger).start(arguments: process.arguments)
      }
    #endif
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
          "app signed in",
          .email(record.email),
          .identifier(record.domainIdentifier),
          .count(items)
        )
      } catch {
        self.signInPassword = ""
        self.progressText = nil
        self.isSigningIn = false
        self.signInError = Self.message(for: error)
        logger.error(
          "app sign-in failed",
          .error(error)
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
          "app resumed an Account",
          .identifier(record.domainIdentifier),
          .userHandle(record.userHandle)
        )
      } catch {
        failed += 1
        logger.error(
          "app resume failed",
          .identifier(record.domainIdentifier),
          .error(error)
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
            "app fetch complete",
            .count(Int(progress.loaded)),
            .count(Int(progress.total))
          )
        }
      }
    }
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
      answerServer = try AnswerServer(variant: variant, logger: logger) {
        [weak self] request, send in
        guard let self else {
          return [.answer(.failure(id: request.requestID, reason: "the app is shutting down"))]
        }
        return await self.handleExtensionRequest(
          request,
          send: send,
          answerText: answerText,
          containerCheck: containerCheck
        )
      }
    } catch {
      logger.error(
        "app failed to start the answer server",
        .error(error)
      )
    }
  }

  private func startTidyLoop(directory: URL) {
    tidyTask = Task.detached {
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(24 * 60 * 60))
        try? LogHousekeeping.tidy(directory: directory)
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

extension AppRuntime {
  /// Runs one extension request. Every request waits for the app's startup so a
  /// Drive that is still resuming answers instead of failing, and the engine's
  /// router retries MEGA's pending connections before it acts (#15).
  func handleExtensionRequest(
    _ request: SocketRequest,
    send: @escaping @Sendable (SocketMessage) -> Void,
    answerText: String,
    containerCheck: (@Sendable () -> Void)?
  ) async -> [SocketMessage] {
    await startupTask?.value
    guard let service else {
      return [.answer(.failure(id: request.requestID, reason: "no app group"))]
    }

    let domain: String?
    switch request {
    case .appDescription(let id):
      containerCheck?()
      return [.progress(.started(id: id)), .answer(.appDescription(id: id, text: answerText))]
    case .fetchContents(_, let value, _), .cancelFetch(_, let value, _):
      domain = value
    }

    guard let domain, let router = service.router(forDomain: domain, appDescription: answerText)
    else {
      return [
        .answer(.failure(id: request.requestID, reason: "no Drive for \(domain ?? "?")"))
      ]
    }
    let answer = await router.handle(request) { progress in
      send(.progress(progress))
    }
    return [.answer(answer)]
  }
}
