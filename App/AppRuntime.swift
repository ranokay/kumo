import AppKit
import KumoLogic
import KumoMega

/// The menu-bar app's runtime. It collects the engine's panel values and the
/// panel's own flags, hands them to `StatusModel`, and performs the actions the
/// views ask for. It holds no panel rules.
@MainActor
final class AppRuntime: ObservableObject {
  let displayName =
    (Bundle.main.object(forInfoDictionaryKey: "KumoDisplayName") as? String) ?? "Kumo"

  @Published var status = "Starting"
  @Published var accounts: [AccountRecord] = []
  /// The sign-in window's fields and step. It is the only place the window's
  /// password lives; a sign-in call in flight keeps its own copy until it
  /// returns, and the form keeps the password only while an attempt still
  /// needs it (see `SignInForm`).
  @Published var signInForm = SignInForm()
  /// True while a sign-in call runs. The window closes on success and the user
  /// may open it again, so this is what stops a second attempt for the same
  /// Account while the first is still on its way to MEGA.
  @Published var isSignInInFlight = false

  /// One panel value per Account, keyed by its domain identifier.
  @Published var panelAccounts: [String: PanelAccount] = [:]
  /// Each Account's live transfers, failed calls and history, as the Transfers
  /// tab and window read them.
  @Published var transfersByAccount: [String: AccountTransfers] = [:]
  @Published var selectedChip: PanelFilter = .all
  @Published var showAllBanners = false
  @Published var panelTab: PanelTab = .transfers
  /// The Notifications tab's history, in the order Kumo recorded it.
  @Published var notificationEntries: [KumoNotification] = []
  /// Settings › General's two notification switches. The status model reads
  /// them from the saved values when an event arrives.
  @Published var notifyConflictsAndErrors: Bool {
    didSet { saveNotificationSettings() }
  }
  @Published var notifyFinishedUploads: Bool {
    didSet { saveNotificationSettings() }
  }
  @Published var appearance: KumoAppearance {
    didSet {
      UserDefaults.standard.set(appearance.rawValue, forKey: KumoAppearance.defaultsKey)
      applyAppearance()
    }
  }

  let logger: KumoLogger
  let appNap: AppNap
  private var answerServer: AnswerServer?
  var service: AccountService?
  var signInWindow: SignInWindowController?
  var settingsWindow: SettingsWindowController?
  var transfersWindow: TransfersWindowController?
  var startupTask: Task<Void, Never>?
  private var notificationTask: Task<Void, Never>?
  private var tidyTask: Task<Void, Never>?
  var transfersRefreshTask: Task<Void, Never>?
  var transfersRefreshUsers = 0
  var panelAccountTasks: [String: Task<Void, Never>] = [:]

  init() {
    let savedNotifications = NotificationSettings(defaults: .standard)
    notifyConflictsAndErrors = savedNotifications.conflictsAndErrors
    notifyFinishedUploads = savedNotifications.finishedUploads
    appearance = KumoAppearance(
      savedValue: UserDefaults.standard.string(forKey: KumoAppearance.defaultsKey)
    )
    let logger = KumoLogger(process: "app")
    self.logger = logger
    self.appNap = AppNap(logger: logger)
  }

  /// What the panel renders, built only from collected Account values and the
  /// panel's flags.
  var panelSnapshot: PanelSnapshot {
    StatusModel.snapshot(
      PanelInput(
        accounts: accounts.map { record in
          panelAccounts[record.domainIdentifier] ?? PanelAccount(record: record)
        },
        banners: [],
        notifications: notificationEntries,
        paused: false,
        selectedChip: selectedChip,
        showAllBanners: showAllBanners
      )
    )
  }

  var menuBarState: MenuBarState {
    panelSnapshot.menuBar
  }

  func start() {
    let process = ProcessInfo.processInfo
    logger.info(
      "app started",
      .path(NSHomeDirectory()),
      .identifier(Bundle.main.bundleIdentifier ?? "?"),
      .version(KumoMegaClient.userAgent())
    )
    applyAppearance()
    LoginItem.register(logger: logger)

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
      notificationEntries = service.notificationEntries
      notificationTask = Task { [weak self] in
        for await entry in service.notificationChanges {
          self?.notificationEntries.append(entry)
        }
      }
      Task { await service.requestNotificationAuthorization() }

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

  func showSettingsWindow() {
    if settingsWindow == nil {
      settingsWindow = SettingsWindowController(runtime: self)
    }
    settingsWindow?.show()
  }

  func confirmQuit() {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Quit \(displayName)?"
    var text =
      "Drives stay browsable and opened files still download, but MEGA's changes don't reach Finder until \(displayName) runs again."
    let unfinished = service?.unfinishedUploadCount() ?? 0
    if unfinished > 0 {
      let files = unfinished == 1 ? "1 unfinished upload" : "\(unfinished) unfinished uploads"
      text += " \(displayName) will start again to finish \(files)."
    }
    alert.informativeText = text
    alert.addButton(withTitle: "Keep Running")
    alert.addButton(withTitle: "Quit")
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    NSApplication.shared.terminate(nil)
  }

  func openInFinder(email: String) {
    guard let service, let record = accounts.first(where: { $0.email == email }) else {
      return
    }
    let logger = self.logger
    Task {
      guard
        let url = await service.fileProvider.userVisibleRootURL(
          identifier: record.domainIdentifier
        )
      else {
        logger.error(
          "app found no Drive folder",
          .identifier(record.domainIdentifier)
        )
        return
      }
      // The user-visible URL is security scoped. Opening it without claiming
      // the scope makes macOS show a permission alert, because the folder's
      // com.apple.macl entry names the extension, not the app. Claiming it
      // lets Finder open the folder.
      let access = url.startAccessingSecurityScopedResource()
      defer {
        if access {
          url.stopAccessingSecurityScopedResource()
        }
      }
      let opened = NSWorkspace.shared.open(url)
      logger.info("app opened the Drive folder", .path(url.path), .flag(opened))
    }
  }

  func openOnMegaNZ() {
    guard let url = URL(string: "https://mega.nz") else { return }  // NOSONAR
    let opened = NSWorkspace.shared.open(url)
    logger.info("app opened mega.nz", .flag(opened))
  }

  /// The work that finishes the SDK clients' cache writes before the process
  /// goes away.
  func takeEngineShutdowns() -> [@concurrent @Sendable () async -> Void] {
    service?.takeEngineShutdowns() ?? []
  }

  func performBannerAction(_ action: BannerAction) {
    logger.info(
      "app was asked to run a banner action",
      .identifier(action.identifier)
    )
  }

  private func applyAppearance() {
    NSApp.appearance = appearance.nsAppearance
  }

  private func saveNotificationSettings() {
    NotificationSettings(
      conflictsAndErrors: notifyConflictsAndErrors,
      finishedUploads: notifyFinishedUploads
    ).save(to: .standard)
  }

  func progressHandler(
    attemptNumber: UInt64? = nil
  ) -> @Sendable (MegaFetchProgress) -> Void {
    { [weak self] progress in
      Task { @MainActor in
        guard let self else { return }
        if let attemptNumber {
          self.signInForm.applyProgress(
            progress.total > 0
              ? "Loading \(progress.loaded) of \(progress.total)…"
              : "Loading…",
            attemptNumber: attemptNumber
          )
        }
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

  static func message(for error: any Error) -> String {
    guard let mega = error as? MegaError else {
      return String(describing: error)
    }
    switch mega {
    case .invalidCredentials:
      return "MEGA didn't accept that email and password."
    case .twoFactorRequired:
      return "MEGA asked for the code from your authenticator app."
    case .twoFactorCodeIncorrect:
      return "MEGA didn't accept that code. Try again."
    case .sessionExpired:
      return "MEGA ended this Session. Sign in again."
    default:
      return "MEGA failed: \(mega)"
    }
  }
}
