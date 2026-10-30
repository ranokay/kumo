@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Synchronization
import Testing

@Suite("Extension downloads")
struct AppConnectionTests {
  @Test("OPEN-1, OPEN-7: a fetch follows the app's byte counts and returns its item")
  func aFetchFollowsTheAppsByteCountsAndReturnsItsItem() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let handle = MegaHandle(0xFFFF_0000_0000_0001)
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: handle,
      holds: true
    )
    defer { app.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(variant: fixture.variant, launcher: RecordingAppLauncher())
    )

    let (progress, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(app.waitUntilHeld())
    #expect(await poll { progress.completedUnitCount == 38 })
    app.release()

    #expect(expectation.wait())
    #expect(progress.completedUnitCount == 76)
    #expect(expectation.url == app.stagedPath)
    let item = try #require(expectation.item)
    let version = try #require(item.itemVersion)
    #expect(item.itemIdentifier.rawValue == fixture.fileIdentifier.hex)
    #expect(
      version.contentVersion == Data(handle.hex.utf8),
      "the item did not carry the downloaded content version")
    #expect(
      version.contentVersion != Data(fixture.file.handle.hex.utf8),
      "the item carried the store row's handle instead of the downloaded one")
  }

  @Test("OPEN-4: cancelling the fetch sends cancel and ends with NSUserCancelledError")
  func cancellingTheFetchSendsCancelAndEndsWithNSUserCancelledError() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: true
    )
    defer { app.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(variant: fixture.variant, launcher: RecordingAppLauncher())
    )

    let (progress, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(app.waitUntilHeld())
    progress.cancel()

    #expect(expectation.wait())
    let error = try #require(expectation.error as NSError?)
    #expect(error.domain == NSCocoaErrorDomain)
    #expect(error.code == NSUserCancelledError)
    #expect(app.cancelledRequests == 1)
    #expect(app.deliveredAnswers == 0, "the fake app answered the cancelled fetch with contents")
  }

  @Test("OPEN-6: an app failure becomes serverUnreachable")
  func anAppFailureBecomesServerUnreachable() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: false,
      answersFailure: true
    )
    defer { app.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(variant: fixture.variant, launcher: RecordingAppLauncher())
    )

    let (_, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(expectation.wait())
    let error = try #require(expectation.error as NSError?)
    #expect(error.domain == NSFileProviderErrorDomain)
    #expect(error.code == NSFileProviderError.serverUnreachable.rawValue)
  }

  @Test("OPEN-6: a launch brings the app up and the same call returns the staged file")
  func aLaunchBringsTheAppUpAndTheSameCallReturnsTheStagedFile() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let handle = MegaHandle(0xFFFF_0000_0000_0002)
    let box = AppServerBox()
    let launcher = RecordingAppLauncher {
      box.server = try? FakeExtensionApp(
        socketURL: fixture.variant.socketURL,
        staged: staged,
        handle: handle,
        holds: false
      )
    }
    defer { box.server?.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(
        variant: fixture.variant,
        launcher: launcher,
        launchWait: 5
      )
    )

    let (_, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(expectation.wait())
    #expect(launcher.launchCount == 1)
    #expect(expectation.url == staged)
    #expect(expectation.error == nil)
  }

  @Test("OPEN-6: a second launch inside the minute is refused and the next one is allowed")
  func aSecondLaunchInsideTheMinuteIsRefusedAndTheNextOneIsAllowed() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let clock = ManualKumoClock()
    AppLaunchLimiter(stampURL: fixture.variant.appLaunchStampURL).recordLaunch(now: clock.now)
    let box = AppServerBox()
    let launcher = RecordingAppLauncher {
      box.server = try? FakeExtensionApp(
        socketURL: fixture.variant.socketURL,
        staged: staged,
        handle: fixture.file.handle,
        holds: false
      )
    }
    defer { box.server?.stop() }

    // The socket stays down and the stamp is fresh: no launch, an answer.
    for _ in 0..<2 {
      let provider = fixture.extensionInstance(
        connection: AppConnection(
          variant: fixture.variant,
          launcher: launcher,
          clock: clock,
          launchWait: 0.2
        )
      )
      let (_, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
      #expect(expectation.wait())
      let error = try #require(expectation.error as NSError?)
      #expect(error.code == NSFileProviderError.serverUnreachable.rawValue)
    }
    #expect(launcher.launchCount == 0)

    clock.advance(by: 61)
    let provider = fixture.extensionInstance(
      connection: AppConnection(
        variant: fixture.variant,
        launcher: launcher,
        clock: clock,
        launchWait: 5
      )
    )
    let (_, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(expectation.wait())
    #expect(launcher.launchCount == 1)
    #expect(expectation.url == staged)
  }

  private func startFetch(
    _ provider: KumoFileProviderExtension,
    item: String
  ) -> (Progress, FetchExpectation) {
    let expectation = FetchExpectation()
    let progress = provider.fetchContents(
      for: NSFileProviderItemIdentifier(item),
      version: nil,
      request: NSFileProviderRequest()
    ) { url, item, error in
      expectation.finish(url: url, item: item, error: error)
    }
    return (progress, expectation)
  }

  private func poll(
    timeout: TimeInterval = 5,
    _ condition: () -> Bool
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }
}

/// A clock the launch limiter tests move by hand.
private final class ManualKumoClock: KumoClock, @unchecked Sendable {
  private let lock = NSLock()
  private var current = Date(timeIntervalSince1970: 1_800_000_000)

  var now: Date {
    lock.lock()
    defer { lock.unlock() }
    return current
  }

  // The clock protocol is async; the limiter only reads `now`.
  // swiftlint:disable:next async_without_await
  func sleep(for _: TimeInterval) async throws {
  }

  func advance(by interval: TimeInterval) {
    lock.lock()
    current = current.addingTimeInterval(interval)
    lock.unlock()
  }
}

private final class AppServerBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: FakeExtensionApp?

  var server: FakeExtensionApp? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }
    set {
      lock.lock()
      stored = newValue
      lock.unlock()
    }
  }
}

private final class FetchExpectation: @unchecked Sendable {
  private let semaphore = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var storedURL: URL?
  private var storedItem: (any NSFileProviderItem)?
  private var storedError: (any Error)?

  var url: URL? {
    lock.lock()
    defer { lock.unlock() }
    return storedURL
  }

  var item: (any NSFileProviderItem)? {
    lock.lock()
    defer { lock.unlock() }
    return storedItem
  }

  var error: (any Error)? {
    lock.lock()
    defer { lock.unlock() }
    return storedError
  }

  func finish(url: URL?, item: (any NSFileProviderItem)?, error: (any Error)?) {
    lock.lock()
    storedURL = url
    storedItem = item
    storedError = error
    lock.unlock()
    semaphore.signal()
  }

  func wait(timeout: TimeInterval = 10) -> Bool {
    semaphore.wait(timeout: .now() + timeout) == .success
  }
}

/// A fake app on the extension's socket. It reports 38 of 76 bytes, optionally
/// holds the call until a test releases or cancels it, then answers with a
/// staged file.
private final class FakeExtensionApp: @unchecked Sendable {
  let stagedPath: URL

  private struct State {
    var cancelled = false
    var contentsAnswers = 0
    var cancels = 0
  }

  private var server: ExtensionSocketServer?
  private let handle: MegaHandle
  private let holds: Bool
  private let answersFailure: Bool
  private let gate = DispatchSemaphore(value: 0)
  private let held = DispatchSemaphore(value: 0)
  private let state = Mutex(State())

  init(
    socketURL: URL,
    staged: URL,
    handle: MegaHandle,
    holds: Bool,
    answersFailure: Bool = false
  ) throws {
    self.stagedPath = staged
    self.handle = handle
    self.holds = holds
    self.answersFailure = answersFailure
    server = try ExtensionSocketServer(path: socketURL) { [self] message, send in
      guard case .request(let request) = message else { return [] }
      switch request {
      case .appDescription(let id):
        return [.answer(.appDescription(id: id, text: "fake app"))]
      case .fetchContents(let id, _, _):
        if answersFailure {
          return [.answer(.failure(id: id, reason: "no MEGA"))]
        }
        send(.progress(.started(id: id)))
        send(.progress(.download(id: id, transferred: 38, total: 76)))
        if holds {
          held.signal()
          _ = gate.wait(timeout: .now() + 10)
        }
        if state.withLock({ $0.cancelled }) {
          return [.answer(.cancelled(id: id))]
        }
        send(.progress(.download(id: id, transferred: 76, total: 76)))
        state.withLock { $0.contentsAnswers += 1 }
        return [
          .answer(.contents(id: id, path: stagedPath.path, handle: handle.hex))
        ]
      case .cancelFetch(let id, _, _):
        state.withLock {
          $0.cancelled = true
          $0.cancels += 1
        }
        gate.signal()
        return [.answer(.cancelled(id: id))]
      }
    }
    server?.start()
  }

  func release() {
    gate.signal()
  }

  func waitUntilHeld() -> Bool {
    held.wait(timeout: .now() + 5) == .success
  }

  var cancelledRequests: Int {
    state.withLock { $0.cancels }
  }

  var deliveredAnswers: Int {
    state.withLock { $0.contentsAnswers }
  }

  func stop() {
    server?.stop()
  }
}
