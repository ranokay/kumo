import AppKit
import Darwin
import Foundation
import KumoLogic

/// Starts Kumo at most once a minute. The stamp is a file in the app group, so
/// the limit holds across extension processes, not only in memory (ADR-0002).
struct AppLaunchLimiter: Sendable {
  struct Stamp: Codable, Sendable {
    let lastLaunch: TimeInterval
  }

  let stampURL: URL
  let interval: TimeInterval

  init(stampURL: URL, interval: TimeInterval = 60) {
    self.stampURL = stampURL
    self.interval = interval
  }

  /// Checks the limit and records the launch in one exclusive section, so two
  /// extension processes cannot both launch inside the interval.
  func claimLaunch(now: Date) -> Bool {
    try? FileManager.default.createDirectory(
      at: stampURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    var claimed = false
    withExclusiveStamp {
      if let stamp = readStamp(),
        now.timeIntervalSince1970 - stamp.lastLaunch < interval
      {
        return
      }
      writeStamp(Stamp(lastLaunch: now.timeIntervalSince1970))
      claimed = true
    }
    return claimed
  }

  private func withExclusiveStamp(_ body: () -> Void) {
    let descriptor = open(stampURL.path, O_RDWR | O_CREAT, 0o600)
    guard descriptor >= 0 else { return }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX) == 0 else { return }
    defer { flock(descriptor, LOCK_UN) }
    body()
  }

  private func readStamp() -> Stamp? {
    guard
      let data = try? Data(contentsOf: stampURL),
      let stamp = try? JSONDecoder().decode(Stamp.self, from: data)
    else {
      return nil
    }
    return stamp
  }

  private func writeStamp(_ stamp: Stamp) {
    guard let data = try? JSONEncoder().encode(stamp) else { return }
    let descriptor = open(stampURL.path, O_WRONLY | O_TRUNC)
    guard descriptor >= 0 else { return }
    defer { close(descriptor) }
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      _ = write(descriptor, base, raw.count)
    }
  }
}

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
    /// The app answered with the File Provider error this failure maps to.
    case uploadFailed(SocketUploadFailureCode)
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

  let variant: Variant
  let limiter: AppLaunchLimiter
  let launcher: any AppLaunching
  let clock: any KumoClock
  let launchWait: TimeInterval
  let downloadTimeout: TimeInterval
  let uploadTimeout: TimeInterval
  let logger: KumoLogger

  init(
    variant: Variant,
    launcher: any AppLaunching,
    clock: any KumoClock = SystemKumoClock(),
    launchWait: TimeInterval = AppConnection.defaultLaunchWait,
    downloadTimeout: TimeInterval = 40,
    uploadTimeout: TimeInterval = AppConnection.defaultUploadTimeout,
    logger: KumoLogger = .shared
  ) {
    self.variant = variant
    self.launcher = launcher
    self.clock = clock
    self.launchWait = launchWait
    self.downloadTimeout = downloadTimeout
    self.uploadTimeout = uploadTimeout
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
    case .failure, .appDescription, .creationBegun, .uploaded, .uploadFailure:
      throw Failure.serverUnreachable
    }
  }

  // Records the creation and returns the identifier the call must use. A
  // replayed `createItem` gets the identifier recorded before a crash.
  // swiftlint:disable:next function_parameter_count
  func beginCreation(
    id: UUID,
    domain: String,
    template: String,
    parent: String?,
    name: String,
    kind: MegaNodeKind
  ) throws -> String {
    let answer = try perform(
      .beginCreation(
        id: id,
        domain: domain,
        template: template,
        parent: parent,
        name: name,
        kind: kind == .folder ? "folder" : "file"
      ),
      timeout: downloadTimeout
    ) { _ in }
    switch answer {
    case .creationBegun(let answerID, let item):
      guard answerID == id else { throw Failure.malformedAnswer }
      return item
    case .uploadFailure(_, _, let code):
      throw Failure.uploadFailed(code)
    case .failure:
      throw Failure.serverUnreachable
    default:
      throw Failure.malformedAnswer
    }
  }

  // Uploads the staged clone and returns the row MEGA's answer committed.
  // swiftlint:disable:next function_parameter_count
  func upload(
    id: UUID,
    domain: String,
    item: String,
    template: String?,
    parent: String?,
    name: String,
    kind: MegaNodeKind,
    path: URL?,
    progress: @escaping @Sendable (Int64, Int64) -> Void
  ) throws -> SocketItem {
    let answer = try perform(
      .upload(
        id: id,
        domain: domain,
        item: item,
        template: template,
        parent: parent,
        name: name,
        kind: kind == .folder ? "folder" : "file",
        path: path?.path
      ),
      timeout: uploadTimeout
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
    case .uploadFailure(_, _, let code):
      throw Failure.uploadFailed(code)
    case .failure, .appDescription, .contents, .creationBegun:
      throw Failure.serverUnreachable
    }
  }

  /// Tells the app the system cancelled the call. It is best effort: the open
  /// fetch answers `.cancelled`, and a lost cancel only leaves the download
  /// running until the app's next request.
  func cancel(id: UUID, domain: String, item: String) {
    let client = ExtensionSocketClient(path: variant.socketURL, timeout: 5)
    _ = try? client.exchange(.cancelFetch(id: id, domain: domain, item: item))
  }

  private func perform(
    _ request: SocketRequest,
    timeout: TimeInterval,
    progress: @escaping @Sendable (SocketProgress) -> Void
  ) throws -> SocketAnswer {
    let first = SendFlag()
    do {
      return try exchange(request, timeout: timeout, progress: progress, sent: first)
    } catch {
      guard Self.isConnectionFailure(error), !first.sent else {
        throw Failure.serverUnreachable
      }
      return try launchAndRetry(request, timeout: timeout, progress: progress)
    }
  }

  private func launchAndRetry(
    _ request: SocketRequest,
    timeout: TimeInterval,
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
        // replaying it would create a second fetch or upload for one call.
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
