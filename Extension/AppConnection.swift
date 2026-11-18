import AppKit
import Foundation
import KumoLogic

/// How the extension starts Kumo. Tests record launches instead.
protocol AppLaunching: Sendable {
  func launchContainingApp(waitingUpTo timeout: TimeInterval) -> Bool
}

/// Starts the `.app` that contains this `.appex`, by URL. Launching by bundle
/// identifier could find a stale copy in a build folder, and a test build must
/// never start the user's Kumo.
struct WorkspaceAppLauncher: AppLaunching {
  let appURL: URL

  func launchContainingApp(waitingUpTo timeout: TimeInterval) -> Bool {
    guard FileManager.default.fileExists(atPath: appURL.path) else { return false }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    let box = LaunchResult()
    let semaphore = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
      box.store(error == nil)
      semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + timeout) == .success else { return false }
    return box.value
  }

  /// `<...>/Kumo.app/Contents/PlugIns/Kumo.appex` → `<...>/Kumo.app`.
  static func containingAppURL(bundle: Bundle = .main) -> URL {
    bundle.bundleURL
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }
}

/// The extension's connection to the app over `kumo.sock`. One call fetches,
/// creates or uploads an item; the app's progress messages feed the call's
/// `Progress`. When nothing listens, it starts Kumo once a minute and waits for
/// its socket.
struct AppConnection: Sendable {
  enum Failure: Error, Equatable {
    case serverUnreachable
    case cancelled
    case malformedAnswer
    /// The app answered a fetch with Kumo's reason. The extension carries it in
    /// the error's `userInfo`, so a reading app can show it.
    case fetchFailed(reason: String?)
    /// The app answered with the File Provider error this failure maps to and
    /// Kumo's reason for it, which the extension carries in the error's
    /// `userInfo` (ADR-0012).
    case uploadFailed(SocketUploadFailureCode, reason: String?)
    /// The name is taken by an item MEGA already has. The extension turns this
    /// into the system's collision error (`NSFileProviderError.h:25-30`).
    case collision(SocketItem)
    /// The item's latest state, which the extension passes with the system's
    /// rejected-deletion error (`NSFileProviderError.h:51-54`).
    case rejectedDeletion(SocketItem)
  }

  /// How long a launched Kumo has to put its socket up. The app's socket comes
  /// up before its resume, and a cold Kumo Dev starts in about a second on this
  /// Mac. Staying at 15 seconds leaves the call short of the 30-second
  /// no-progress rule the app itself enforces (ADR-0013) and inside the
  /// download time the File Provider header grants.
  static let defaultLaunchWait: TimeInterval = 15

  /// An upload can spend minutes in the SDK before its first progress frame.
  /// Each read gets this long, and the app's own no-progress rule owns the
  /// transfer (ADR-0012).
  static let defaultUploadTimeout: TimeInterval = 300

  /// How long a thumbnail call waits for a launched Kumo's socket. ADR-0017
  /// rejects failing after a short wait, and the system cancels a request it no
  /// longer needs, so this only bounds the app's launch, not the answer.
  static let defaultThumbnailLaunchWait: TimeInterval = 60

  struct Timeouts: Sendable {
    let download: TimeInterval
    let upload: TimeInterval
    let thumbnailLaunch: TimeInterval

    init(
      download: TimeInterval = 40,
      upload: TimeInterval = AppConnection.defaultUploadTimeout,
      thumbnailLaunch: TimeInterval = AppConnection.defaultThumbnailLaunchWait
    ) {
      self.download = download
      self.upload = upload
      self.thumbnailLaunch = thumbnailLaunch
    }
  }

  static let defaultTimeouts = Timeouts()

  /// A write that has no progress frames to report.
  private static let noProgress: @Sendable (SocketProgress) -> Void = { _ in
    // Creations, modifies and deletes only answer at the end.
  }
  let variant: Variant
  let limiter: AppLaunchLimiter
  let launcher: any AppLaunching
  let clock: any KumoClock
  let launchWait: TimeInterval
  let timeouts: Timeouts
  let logger: KumoLogger

  var downloadTimeout: TimeInterval { timeouts.download }
  var uploadTimeout: TimeInterval { timeouts.upload }
  var thumbnailLaunchWait: TimeInterval { timeouts.thumbnailLaunch }

  init(
    variant: Variant,
    launcher: any AppLaunching,
    clock: any KumoClock = SystemKumoClock(),
    launchWait: TimeInterval = AppConnection.defaultLaunchWait,
    timeouts: Timeouts = AppConnection.defaultTimeouts,
    logger: KumoLogger = .shared
  ) {
    self.variant = variant
    self.launcher = launcher
    self.clock = clock
    self.launchWait = launchWait
    self.timeouts = timeouts
    self.logger = logger
    self.limiter = AppLaunchLimiter(stampURL: variant.appLaunchStampURL)
  }

  static func standard(variant: Variant) -> AppConnection {
    AppConnection(
      variant: variant,
      launcher: WorkspaceAppLauncher(
        appURL: WorkspaceAppLauncher.containingAppURL()
      )
    )
  }

  /// The staged file's path and the handle of the bytes it holds.
  func fetchContents(
    id: UUID,
    domain: String,
    item: String,
    progress: @escaping @Sendable (Int64, Int64) -> Void
  ) throws -> (path: URL, handle: String) {
    let answer = try perform(
      .fetchContents(id: id, domain: domain, item: item),
      timeout: downloadTimeout
    ) { value in
      if case .download(_, let transferred, let total) = value {
        progress(transferred, total)
      }
    }

    switch answer {
    case .contents(let answerID, let path, let handle):
      guard answerID == id else { throw Failure.malformedAnswer }
      return (URL(fileURLWithPath: path), handle)
    case .cancelled:
      throw Failure.cancelled
    case .failure(_, let reason):
      throw Failure.fetchFailed(reason: reason)
    case .appDescription, .creationBegun, .reimported, .thumbnails, .uploaded,
      .modified, .deleted, .uploadFailure, .collision, .deletionRejected,
      .partialContents:
      throw Failure.serverUnreachable
    }
  }

  // Records the creation and returns the identifier the call must use. A
  // replayed `createItem` gets the identifier recorded before a crash.
  func beginCreation(
    id: UUID,
    domain: String,
    template: String,
    parent: String?,
    name: String,
    kind: MegaNodeKind,
    deletionConflicted: Bool
  ) throws -> String {
    let answer = try perform(
      .beginCreation(
        id: id,
        domain: domain,
        template: template,
        parent: parent,
        name: name,
        kind: kind == .folder ? "folder" : "file",
        deletionConflicted: deletionConflicted
      ),
      timeout: downloadTimeout,
      progress: Self.noProgress
    )
    switch answer {
    case .creationBegun(let answerID, let item):
      guard answerID == id else { throw Failure.malformedAnswer }
      return item
    case .uploadFailure(_, let reason, let code):
      throw Failure.uploadFailed(code, reason: reason)
    case .failure:
      throw Failure.serverUnreachable
    default:
      throw Failure.malformedAnswer
    }
  }

  // Uploads the staged clone and returns the row MEGA's answer committed.
  func upload(
    _ request: SocketRequest,
    progress: @escaping @Sendable (Int64, Int64) -> Void
  ) throws -> SocketItem {
    guard case .upload = request else { throw Failure.malformedAnswer }
    let id = request.requestID
    let answer = try perform(
      request,
      timeout: uploadTimeout,
      relaunchOnDisconnect: true
    ) { value in
      if case .upload(_, let transferred, let total) = value {
        progress(transferred, total)
      }
    }
    switch answer {
    case .uploaded(let answerID, let item):
      guard answerID == id else { throw Failure.malformedAnswer }
      return item
    case .cancelled:
      throw Failure.cancelled
    case .collision(_, let item):
      throw Failure.collision(item)
    case .uploadFailure(_, let reason, let code):
      throw Failure.uploadFailed(code, reason: reason)
    case .failure, .appDescription, .contents, .partialContents, .creationBegun,
      .reimported, .thumbnails, .modified, .deleted, .deletionRejected:
      throw Failure.serverUnreachable
    }
  }

  /// Renames or moves the item and answers MEGA's resulting row. `parent` is
  /// nil for the Drive root and the Trash container's raw value for the Trash.
  func modify(
    id: UUID,
    domain: String,
    item: String,
    parent: String?,
    name: String
  ) throws -> SocketItem {
    let answer = try perform(
      .modify(id: id, domain: domain, item: item, parent: parent, name: name),
      timeout: uploadTimeout,
      progress: Self.noProgress
    )
    switch answer {
    case .modified(let answerID, let item):
      guard answerID == id else { throw Failure.malformedAnswer }
      return item
    case .collision(_, let item):
      throw Failure.collision(item)
    case .uploadFailure(_, let reason, let code):
      throw Failure.uploadFailed(code, reason: reason)
    case .failure:
      throw Failure.serverUnreachable
    default:
      throw Failure.malformedAnswer
    }
  }

  /// Deletes the item: outside the Trash that moves it to the Rubbish Bin.
  func delete(
    id: UUID, domain: String, item: String, recursive: Bool, version: SocketItemVersion?
  ) throws {
    let answer = try perform(
      .delete(id: id, domain: domain, item: item, recursive: recursive, version: version),
      timeout: uploadTimeout,
      progress: Self.noProgress
    )
    switch answer {
    case .deleted(let answerID):
      guard answerID == id else { throw Failure.malformedAnswer }
      return
    case .deletionRejected(let answerID, let item):
      guard answerID == id else { throw Failure.malformedAnswer }
      throw Failure.rejectedDeletion(item)
    case .uploadFailure(_, let reason, let code):
      throw Failure.uploadFailed(code, reason: reason)
    case .failure:
      throw Failure.serverUnreachable
    default:
      throw Failure.malformedAnswer
    }
  }

  /// Tells the app the system cancelled the call. It is best effort: the open
  /// fetch answers `.cancelled`, and a lost cancel only leaves the download
  /// running until the app's next request.
  func cancel(id: UUID, domain: String, item: String) {
    let client = ExtensionSocketClient(path: variant.socketURL, timeout: 5)
    _ = try? client.exchange(.cancelFetch(id: id, domain: domain, item: item))
  }

  func perform(
    _ request: SocketRequest,
    timeout: TimeInterval,
    launchWait: TimeInterval? = nil,
    relaunchOnDisconnect: Bool = false,
    progress: @escaping @Sendable (SocketProgress) -> Void
  ) throws -> SocketAnswer {
    let first = SendFlag()
    do {
      return try exchange(request, timeout: timeout, progress: progress, sent: first)
    } catch {
      guard Self.isConnectionFailure(error) else {
        throw Failure.serverUnreachable
      }
      guard !first.sent else {
        // The call reached the app and the connection then dropped. The SDK
        // keeps the transfer, so a fresh app resumes it.
        if relaunchOnDisconnect {
          relaunchIfAllowed()
        }
        throw Failure.serverUnreachable
      }
      return try launchAndRetry(
        request,
        timeout: timeout,
        launchWait: launchWait ?? self.launchWait,
        progress: progress
      )
    }
  }

  /// Starts Kumo again for an upload call it lost. The call is not replayed:
  /// the app's SDK resumes the transfer, and the system's retry attaches to it.
  private func relaunchIfAllowed() {
    guard limiter.claimLaunch(now: clock.now) else {
      logger.info("app relaunch refused by the one-minute limit")
      return
    }
    let launched = launcher.launchContainingApp(waitingUpTo: 5)
    logger.info("app relaunched for an open upload", .flag(launched))
  }

  private func launchAndRetry(
    _ request: SocketRequest,
    timeout: TimeInterval,
    launchWait: TimeInterval,
    progress: @escaping @Sendable (SocketProgress) -> Void
  ) throws -> SocketAnswer {
    let now = clock.now
    if limiter.claimLaunch(now: now) {
      let launched = launcher.launchContainingApp(waitingUpTo: 5)
      logger.info("app launch attempted", .flag(launched))
      guard launched else {
        throw Failure.serverUnreachable
      }
    } else {
      // Another call launched Kumo less than a minute ago. Don't launch
      // again, but give its socket the same bounded time to appear.
      logger.info("app launch refused by the one-minute limit")
    }

    // The socket retry is bounded by wall time: the injected clock only governs
    // the once-a-minute launch limit.
    let deadline = Date().addingTimeInterval(launchWait)
    while Date() < deadline {
      Thread.sleep(forTimeInterval: 0.1)
      let attempt = SendFlag()
      do {
        return try exchange(request, timeout: timeout, progress: progress, sent: attempt)
      } catch {
        // A request that was already sent may still be handled by the app;
        // replaying it would create a second fetch, upload or thumbnail call.
        guard Self.isConnectionFailure(error), !attempt.sent else {
          throw Failure.serverUnreachable
        }
      }
    }
    throw Failure.serverUnreachable
  }

  private func exchange(
    _ request: SocketRequest,
    timeout: TimeInterval,
    progress: @escaping @Sendable (SocketProgress) -> Void,
    sent: SendFlag
  ) throws -> SocketAnswer {
    let client = ExtensionSocketClient(path: variant.socketURL, timeout: timeout)
    return try client.exchange(
      request,
      sent: { sent.mark() },
      progress: progress
    )
  }

  private static func isConnectionFailure(_ error: any Error) -> Bool {
    guard let socket = error as? UnixSocketError else { return false }
    switch socket {
    case .connectFailed, .createFailed, .closed, .timedOut:
      return true
    default:
      return false
    }
  }
}

/// Whether a request frame reached the app. A failure after this point must
/// not be retried with the same call.
nonisolated final class SendFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = false

  var sent: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }

  func mark() {
    lock.lock()
    stored = true
    lock.unlock()
  }
}

nonisolated private final class LaunchResult: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = false

  var value: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }

  func store(_ launched: Bool) {
    lock.lock()
    stored = launched
    lock.unlock()
  }
}

extension AppConnection {
  /// Asks the app whether an item the system is re-offering after a store
  /// rebuild already has a row. A nil item means it has none, and the call
  /// creates the item; `fetchContent` says the file on disk is stale and the
  /// cloud version must be fetched (ADR-0003, CONF-12).
  func reimport(
    id: UUID,
    domain: String,
    parent: String?,
    name: String,
    kind: MegaNodeKind,
    path: String?,
    inTrash: Bool
  ) throws -> (item: SocketItem?, fetchContent: Bool) {
    let answer = try perform(
      .reimport(
        id: id,
        domain: domain,
        parent: parent,
        name: name,
        kind: kind == .folder ? "folder" : "file",
        path: path,
        inTrash: inTrash
      ),
      timeout: uploadTimeout,
      progress: Self.noProgress
    )
    switch answer {
    case .reimported(let answerID, let item, let fetchContent):
      guard answerID == id else { throw Failure.malformedAnswer }
      return (item, fetchContent)
    case .uploadFailure(_, let reason, let code):
      throw Failure.uploadFailed(code, reason: reason)
    case .failure:
      throw Failure.serverUnreachable
    default:
      throw Failure.malformedAnswer
    }
  }

}
