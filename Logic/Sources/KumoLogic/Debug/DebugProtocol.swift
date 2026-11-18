#if KUMO_DEBUG
  import Foundation

  /// The debug socket's typed request. Its password travels in the frame and is
  /// never written to a log; `description` redacts it.
  public enum DebugRequest: Sendable, Equatable {
    case signIn(id: UUID, email: String, password: String)
    case driveStates(id: UUID)
    case waitUntilStable(id: UUID, account: String, timeout: TimeInterval)
    /// The row at a slash-separated path below the Drive root, or by 16 hex
    /// identifier for an item whose path no longer exists because it is in the
    /// Trash.
    case readRow(id: UUID, account: String, path: String)
    /// Finder's Remove Download, so a live test can evict without a sandboxed
    /// app's domain access.
    case evictItem(id: UUID, account: String, path: String)
    /// Remove Download for an item the store has no row for yet, such as a
    /// file whose create call is still open. The identifier comes from
    /// `fileproviderctl evaluate`.
    case evictIdentifier(id: UUID, account: String, identifier: String)
    /// A named stop point: keeps the Drive's working-set signal until the
    /// matching release, so a live test can put several changes in the store
    /// before fileproviderd enumerates them.
    case holdWorkingSetSignal(id: UUID, account: String)
    case releaseWorkingSetSignal(id: UUID, account: String)
    /// Runs one catch-up through the wake and network path, timeout included.
    case forceCatchUp(id: UUID, account: String)
    /// Re-reads the whole tree and reconciles the store, as a server-forced
    /// reload does.
    case forceReload(id: UUID, account: String)
    /// Puts a file or folder into the Drive's user-visible folder, as a user
    /// would, so an upload scenario needs no sandbox exception. The source is
    /// a path in the app group; a folder has none.
    case placeItem(id: UUID, account: String, path: String, source: String?, kind: String)
    /// Renames, moves, trashes, removes or restores an item in the Drive's
    /// user-visible folder, so a live scenario exercises the calls Finder
    /// makes. `destination` is a new name for `rename`, a Drive path for `move`
    /// and `restore`, and unused for `trash` and `remove`.
    case changeItem(
      id: UUID, account: String, operation: String, path: String, destination: String?)
    /// Arms the next rename or move of the item at `path` to apply another name
    /// or existing parent on MEGA and return it. UPLOAD-1 and UPLOAD-2 need a
    /// completion that differs from what the call asked for; a release build
    /// compiles this command out.
    case armEdit(
      id: UUID, account: String, path: String, name: String?, parentPath: String?)
    /// Arms a named stop point. The work that reaches it holds until
    /// `releaseStopPoint`, so a live test can change MEGA between the staged
    /// upload and the copy that commits it (CONF-2). `upload-commit` is the
    /// point just before that copy.
    case armStopPoint(id: UUID, account: String, point: String)
    /// Waits until the armed point holds, or the timeout passes first.
    case waitForStopPoint(id: UUID, account: String, point: String, timeout: TimeInterval)
    /// Lets the work held at the point continue.
    case releaseStopPoint(id: UUID, account: String, point: String)
    /// The name the system reports for the item's user-visible file, which is
    /// how a completion's rename is observed (UPLOAD-7).
    case readLocalName(id: UUID, account: String, identifier: String)
    /// The uploads the Account is running, including the bytes an SDK resumed
    /// transfer started from (UPLOAD-18).
    case uploadStates(id: UUID, account: String)
    /// Caps the SDK's upload speed for UPLOAD-4 and UPLOAD-18.
    case setUploadSpeed(id: UUID, account: String, bytesPerSecond: Int64)
    /// Caps the SDK's download speed, so TRANSFER-5 can cancel a running one.
    case setDownloadSpeed(id: UUID, account: String, bytesPerSecond: Int64)
    /// Sets the two Notifications switches the way Settings › General does.
    /// NOTIF-5 uses it to compare a finished upload with each switch value.
    case setNotificationSwitches(
      id: UUID, conflictsAndErrors: Bool, finishedUploads: Bool)
    /// The macOS notifications Kumo has delivered, with the authorization status
    /// the system reports. NOTIF-5 asserts on this state.
    case deliveredNotifications(id: UUID)
    /// Deletes the Account's item store and builds a new one from the SDK, then
    /// asks the system to re-import the items on disk (ADR-0003, CONF-12).
    case deleteItemStore(id: UUID, account: String)
    /// Answers the Account's extension requests retryably, as if MEGA were
    /// unreachable, so a live test can leave an edit on disk MEGA has never seen
    /// (CONF-12).
    case setOffline(id: UUID, account: String, offline: Bool)
    /// The Transfers tab and window's rows for one Account: live transfers,
    /// unresolved failed calls and the last 24 hours (TRANSFER-2, TRANSFER-4).
    case transfers(id: UUID, account: String)
    /// Cancel from the Transfers UI, by item identifier. `kind` is "upload" or
    /// "download" (TRANSFER-4, TRANSFER-5).
    case cancelTransfer(id: UUID, account: String, item: String, kind: String)
    /// The Drive's Retry, which clears only this Account's final failed calls.
    case retryFailedUploads(id: UUID, account: String)
    /// Makes this Account answer uploads with `code` until cleared, so UPLOAD-6
    /// can observe what Finder shows for each error. A nil code clears it.
    case refuseUploads(id: UUID, account: String, code: String?)
    /// Opens the Transfers window the gear menu opens, so a GUI check can drive
    /// its real Cancel and Retry buttons.
    case showTransfersWindow(id: UUID)
    /// Opens the sign-in window the panel's Sign In item opens, so a GUI check
    /// can read it. `step` is "credentials", "code" or "wrong-code": the code
    /// states are the ones a two-factor Account reaches, which no test Account
    /// can, so the check reads the window rather than signing in.
    case showSignInWindow(id: UUID, step: String)
    /// Asks the app to quit through the same `NSApplication.terminate` path the
    /// panel's Quit item uses. UPLOAD-18 restarts it from the extension.
    case quit(id: UUID)
    /// Opens the Quit dialog the panel's Quit item shows, so a live check can
    /// read its text without finding the menu-bar icon.
    case showQuitPrompt(id: UUID)
  }

  extension DebugRequest: CustomStringConvertible, CustomDebugStringConvertible {
    /// Safe for logs: a command name and its request id only.
    public var commandName: String {
      switch self {
      case .signIn: return "signIn"
      case .driveStates: return "driveStates"
      case .waitUntilStable: return "waitUntilStable"
      case .readRow: return "readRow"
      case .evictItem: return "evictItem"
      case .evictIdentifier: return "evictIdentifier"
      case .holdWorkingSetSignal: return "holdWorkingSetSignal"
      case .releaseWorkingSetSignal: return "releaseWorkingSetSignal"
      case .forceCatchUp: return "forceCatchUp"
      case .forceReload: return "forceReload"
      case .placeItem: return "placeItem"
      case .changeItem: return "changeItem"
      case .armEdit: return "armEdit"
      case .armStopPoint: return "armStopPoint"
      case .waitForStopPoint: return "waitForStopPoint"
      case .releaseStopPoint: return "releaseStopPoint"
      case .readLocalName: return "readLocalName"
      case .uploadStates: return "uploadStates"
      case .setUploadSpeed: return "setUploadSpeed"
      case .setDownloadSpeed: return "setDownloadSpeed"
      case .setNotificationSwitches: return "setNotificationSwitches"
      case .deliveredNotifications: return "deliveredNotifications"
      case .deleteItemStore: return "deleteItemStore"
      case .setOffline: return "setOffline"
      case .transfers: return "transfers"
      case .cancelTransfer: return "cancelTransfer"
      case .retryFailedUploads: return "retryFailedUploads"
      case .refuseUploads: return "refuseUploads"
      case .showTransfersWindow: return "showTransfersWindow"
      case .showSignInWindow: return "showSignInWindow"
      case .quit: return "quit"
      case .showQuitPrompt: return "showQuitPrompt"
      }
    }

    public var requestID: UUID {
      switch self {
      case .signIn(let id, _, _),
        .driveStates(let id),
        .waitUntilStable(let id, _, _),
        .readRow(let id, _, _),
        .evictItem(let id, _, _),
        .evictIdentifier(let id, _, _),
        .holdWorkingSetSignal(let id, _),
        .releaseWorkingSetSignal(let id, _),
        .forceCatchUp(let id, _),
        .forceReload(let id, _),
        .placeItem(let id, _, _, _, _),
        .changeItem(let id, _, _, _, _),
        .armEdit(let id, _, _, _, _),
        .armStopPoint(let id, _, _),
        .waitForStopPoint(let id, _, _, _),
        .releaseStopPoint(let id, _, _),
        .readLocalName(let id, _, _),
        .uploadStates(let id, _),
        .setUploadSpeed(let id, _, _),
        .setDownloadSpeed(let id, _, _),
        .setNotificationSwitches(let id, _, _),
        .deliveredNotifications(let id),
        .deleteItemStore(let id, _),
        .setOffline(let id, _, _),
        .transfers(let id, _),
        .cancelTransfer(let id, _, _, _),
        .retryFailedUploads(let id, _),
        .refuseUploads(let id, _, _),
        .showTransfersWindow(let id),
        .showSignInWindow(let id, _),
        .quit(let id),
        .showQuitPrompt(let id):
        return id
      }
    }

    public var description: String {
      switch self {
      case .signIn(let id, let email, _):
        return "signIn(id: \(id.uuidString), email: \(email), password: <redacted>)"
      case .driveStates(let id):
        return "driveStates(id: \(id.uuidString))"
      case .waitUntilStable(let id, let account, let timeout):
        return "waitUntilStable(id: \(id.uuidString), account: \(account), timeout: \(timeout))"
      case .readRow(let id, let account, let path):
        return "readRow(id: \(id.uuidString), account: \(account), path: \(path))"
      case .evictItem(let id, let account, let path):
        return "evictItem(id: \(id.uuidString), account: \(account), path: \(path))"
      case .evictIdentifier(let id, let account, let identifier):
        return
          "evictIdentifier(id: \(id.uuidString), account: \(account), identifier: \(identifier))"
      case .holdWorkingSetSignal(let id, let account):
        return "holdWorkingSetSignal(id: \(id.uuidString), account: \(account))"
      case .releaseWorkingSetSignal(let id, let account):
        return "releaseWorkingSetSignal(id: \(id.uuidString), account: \(account))"
      case .forceCatchUp(let id, let account):
        return "forceCatchUp(id: \(id.uuidString), account: \(account))"
      case .forceReload(let id, let account):
        return "forceReload(id: \(id.uuidString), account: \(account))"
      case .placeItem(let id, let account, let path, let source, let kind):
        return
          "placeItem(id: \(id.uuidString), account: \(account), path: \(path), source: \(source ?? "-"), kind: \(kind))"
      case .changeItem(let id, let account, let operation, let path, let destination):
        return
          "changeItem(id: \(id.uuidString), account: \(account), operation: \(operation), path: \(path), destination: \(destination ?? "-"))"
      case .armEdit(let id, let account, let path, let name, let parentPath):
        return
          "armEdit(id: \(id.uuidString), account: \(account), path: \(path), name: \(name ?? "-"), parentPath: \(parentPath ?? "-"))"
      case .armStopPoint(let id, let account, let point):
        return
          "armStopPoint(id: \(id.uuidString), account: \(account), point: \(point))"
      case .waitForStopPoint(let id, let account, let point, let timeout):
        return
          "waitForStopPoint(id: \(id.uuidString), account: \(account), point: \(point), timeout: \(timeout))"
      case .releaseStopPoint(let id, let account, let point):
        return
          "releaseStopPoint(id: \(id.uuidString), account: \(account), point: \(point))"
      case .readLocalName(let id, let account, let identifier):
        return
          "readLocalName(id: \(id.uuidString), account: \(account), identifier: \(identifier))"
      case .uploadStates(let id, let account):
        return "uploadStates(id: \(id.uuidString), account: \(account))"
      case .setUploadSpeed(let id, let account, let bytesPerSecond):
        return
          "setUploadSpeed(id: \(id.uuidString), account: \(account), bytesPerSecond: \(bytesPerSecond))"
      case .setDownloadSpeed(let id, let account, let bytesPerSecond):
        return
          "setDownloadSpeed(id: \(id.uuidString), account: \(account), bytesPerSecond: \(bytesPerSecond))"
      case .setNotificationSwitches(let id, let conflictsAndErrors, let finishedUploads):
        return
          "setNotificationSwitches(id: \(id.uuidString), conflictsAndErrors: \(conflictsAndErrors), finishedUploads: \(finishedUploads))"
      case .deliveredNotifications(let id):
        return "deliveredNotifications(id: \(id.uuidString))"
      case .deleteItemStore(let id, let account):
        return "deleteItemStore(id: \(id.uuidString), account: \(account))"
      case .setOffline(let id, let account, let offline):
        return "setOffline(id: \(id.uuidString), account: \(account), offline: \(offline))"
      case .transfers(let id, let account):
        return "transfers(id: \(id.uuidString), account: \(account))"
      case .cancelTransfer(let id, let account, let item, let kind):
        return
          "cancelTransfer(id: \(id.uuidString), account: \(account), item: \(item), kind: \(kind))"
      case .retryFailedUploads(let id, let account):
        return "retryFailedUploads(id: \(id.uuidString), account: \(account))"
      case .refuseUploads(let id, let account, let code):
        return "refuseUploads(id: \(id.uuidString), account: \(account), code: \(code ?? "-"))"
      case .showTransfersWindow(let id):
        return "showTransfersWindow(id: \(id.uuidString))"
      case .showSignInWindow(let id, let step):
        return "showSignInWindow(id: \(id.uuidString), step: \(step))"
      case .quit(let id):
        return "quit(id: \(id.uuidString))"
      case .showQuitPrompt(let id):
        return "showQuitPrompt(id: \(id.uuidString))"
      }
    }

    public var debugDescription: String { description }
  }

  public enum DebugSignInPath: String, Codable, Sendable, Equatable {
    /// The Account was not in the registry and a password signed it in.
    case signedIn
    /// The Account was already in the registry and its Session resumed it.
    case resumed
  }

  public enum DebugAnswer: Sendable, Equatable {
    case signedIn(id: UUID, email: String, path: DebugSignInPath)
    case driveStates(id: UUID, drives: [DebugDriveState])
    /// The system answered `waitForStabilization`; `elapsed` is its duration.
    case stable(id: UUID, elapsed: TimeInterval)
    case row(id: UUID, row: DebugRow)
    case evicted(id: UUID)
    case signalHeld(id: UUID)
    case signalReleased(id: UUID)
    case caughtUp(id: UUID)
    case reloaded(id: UUID)
    case itemPlaced(id: UUID)
    case itemChanged(id: UUID)
    case editArmed(id: UUID)
    case stopArmed(id: UUID)
    case stopped(id: UUID)
    case stopReleased(id: UUID)
    case localName(id: UUID, name: String?)
    case uploads(id: UUID, uploads: [DebugUpload])
    case uploadSpeedSet(id: UUID, applied: Bool)
    case downloadSpeedSet(id: UUID, applied: Bool)
    case notificationSwitchesSet(id: UUID)
    case deliveredNotifications(
      id: UUID, notifications: [DebugDeliveredNotification], authorization: String)
    /// The rebuilt store's size and its new epoch, which CONF-12 proves changed.
    case itemStoreDeleted(id: UUID, itemCount: Int, epoch: String)
    case offlineSet(id: UUID, offline: Bool)
    case transfers(id: UUID, transfers: DebugTransfers)
    case transferCancelled(id: UUID)
    case uploadsRetried(id: UUID, count: Int)
    case uploadRefusalSet(id: UUID, code: String?)
    case transfersWindowShown(id: UUID)
    case signInWindowShown(id: UUID)
    case quitting(id: UUID)
    case quitPromptShown(id: UUID)
    case failure(id: UUID, reason: String)
  }

  /// One Account's Transfers rows, as the debug socket reports them. The live
  /// test builds the same `TransfersInput` the app does, so the model's rules
  /// are what it checks.
  public struct DebugTransfers: Codable, Sendable, Equatable {
    public struct Live: Codable, Sendable, Equatable {
      public let item: String
      public let name: String
      public let direction: String
      public let transferred: Int64
      public let total: Int64
      public let state: String
      public let keepsDownloaded: Bool

      public init(
        item: String, name: String, direction: String,
        transferred: Int64, total: Int64, state: String,
        keepsDownloaded: Bool
      ) {
        self.item = item
        self.name = name
        self.direction = direction
        self.transferred = transferred
        self.total = total
        self.state = state
        self.keepsDownloaded = keepsDownloaded
      }
    }

    public struct Failed: Codable, Sendable, Equatable {
      public let account: String?
      public let item: String
      public let name: String
      public let reason: String
      public let code: String
      public let cancelled: Bool
      public let date: Double

      public init(
        account: String?, item: String, name: String, reason: String, code: String,
        cancelled: Bool, date: Double
      ) {
        self.account = account
        self.item = item
        self.name = name
        self.reason = reason
        self.code = code
        self.cancelled = cancelled
        self.date = date
      }
    }

    public struct History: Codable, Sendable, Equatable {
      public let account: String?
      public let item: String
      public let name: String
      public let direction: String
      public let outcome: String
      public let date: Double

      public init(
        account: String?, item: String, name: String, direction: String,
        outcome: String, date: Double
      ) {
        self.account = account
        self.item = item
        self.name = name
        self.direction = direction
        self.outcome = outcome
        self.date = date
      }
    }

    public let account: String?
    public let live: [Live]
    public let failed: [Failed]
    public let history: [History]

    public init(account: String?, live: [Live], failed: [Failed], history: [History]) {
      self.account = account
      self.live = live
      self.failed = failed
      self.history = history
    }
  }

  /// One upload as the debug socket reports it.
  public struct DebugUpload: Codable, Sendable, Equatable {
    public let item: String
    public let name: String
    public let transferred: Int64
    public let total: Int64
    public let resumedFrom: Int64?
    public let running: Bool

    public init(
      item: String,
      name: String,
      transferred: Int64,
      total: Int64,
      resumedFrom: Int64?,
      running: Bool
    ) {
      self.item = item
      self.name = name
      self.transferred = transferred
      self.total = total
      self.resumedFrom = resumedFrom
      self.running = running
    }
  }

  /// One delivered macOS notification, as NOTIF-5 reads it.
  public struct DebugDeliveredNotification: Codable, Sendable, Equatable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
      self.title = title
      self.body = body
    }
  }

  /// Every request carries the per-run token the app read before it started
  /// listening. The app checks it before dispatching anything.
  public struct DebugRequestEnvelope: Codable, Sendable, Equatable {
    public let token: String
    public let request: DebugRequest

    public init(token: String, request: DebugRequest) {
      self.token = token
      self.request = request
    }
  }

  public enum DebugMessage: Sendable, Equatable {
    case request(DebugRequestEnvelope)
    case answer(DebugAnswer)
  }

#endif
