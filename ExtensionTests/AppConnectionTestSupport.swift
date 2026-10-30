@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Synchronization

final class ManualKumoClock: KumoClock, @unchecked Sendable {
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

final class AppServerBox: @unchecked Sendable {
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

final class FetchExpectation: @unchecked Sendable {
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
final class FakeExtensionApp: @unchecked Sendable {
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
