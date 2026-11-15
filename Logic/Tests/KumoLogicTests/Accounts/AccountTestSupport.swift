// The ports are async; these test doubles answer without suspension.
// swiftlint:disable async_without_await

import Foundation
import KumoLogic
import KumoMegaFake
import Synchronization
import Testing

/// Records the File Provider calls the engine makes and reads the store at the
/// moment a domain is added, so a test can show the store was already full.
final class RecordingFileProviderManager: FileProviderManaging, @unchecked Sendable {
  struct Add: Sendable, Equatable {
    let identifier: String
    let displayName: String
    let itemCountAtAdd: Int?
  }

  struct ResolvedSignal: Sendable, Equatable {
    let identifier: String
    let error: FileProviderResolvedError
  }

  private struct State {
    var adds: [Add] = []
    var domains: [String] = []
    var states: [FileProviderDomainState] = []
    var stabilizationCalls: [String] = []
    var downloadRequests: [String] = []
    var resolvedSignals: [ResolvedSignal] = []
    var evictions: [String] = []
    var workingSetSignals: [String] = []
    var localNames: [String: String] = [:]
    var signalsInFlight = 0
    var maxSignalsInFlight = 0
    var failSignals = false
    var reimports: [Reimport] = []
    /// How many `reimportItems` calls fail before one is accepted.
    var reimportFailures = 0
    /// "signal" and "stabilize" in the order the engine reached them.
    var events: [String] = []
  }

  private let storeDirectory: URL
  private let stabilizationError: (any Error)?
  private let state = Mutex(State())
  private let signalGate = SignalGate()

  init(storeDirectory: URL, stabilizationError: (any Error)? = nil) {
    self.storeDirectory = storeDirectory
    self.stabilizationError = stabilizationError
  }

  var adds: [Add] {
    state.withLock { $0.adds }
  }

  var domains: [String] {
    state.withLock { $0.domains }
  }

  var downloadRequests: [String] {
    state.withLock { $0.downloadRequests }
  }

  var resolvedSignals: [ResolvedSignal] {
    state.withLock { $0.resolvedSignals }
  }

  var workingSetSignals: [String] {
    state.withLock { $0.workingSetSignals }
  }

  var reimports: [Reimport] {
    state.withLock { $0.reimports }
  }

  /// Makes the next `count` re-import calls fail, so a test can see the marker
  /// stay up and the retries run (CONF-12).
  func failReimports(_ count: Int) {
    state.withLock { $0.reimportFailures = count }
  }

  var maxSignalsInFlight: Int {
    state.withLock { $0.maxSignalsInFlight }
  }

  var failSignals: Bool {
    get { state.withLock { $0.failSignals } }
    set { state.withLock { $0.failSignals = newValue } }
  }

  var events: [String] {
    state.withLock { $0.events }
  }

  /// Closes the gate so the next working-set signal stays in flight until a
  /// test opens it again.
  func holdWorkingSetSignals() {
    signalGate.close()
  }

  func releaseWorkingSetSignals() {
    signalGate.open()
  }

  func signalWorkingSet(driveIdentifier: String) async -> Bool {
    state.withLock { state in
      state.workingSetSignals.append(driveIdentifier)
      state.events.append("signal")
      state.signalsInFlight += 1
      state.maxSignalsInFlight = max(state.maxSignalsInFlight, state.signalsInFlight)
    }
    await signalGate.waitIfClosed()
    return state.withLock { state in
      state.signalsInFlight -= 1
      return !state.failSignals
    }
  }

  /// Waits, on wall time, until `count` working-set signals have started.
  func waitForWorkingSetSignals(_ count: Int, timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if workingSetSignals.count >= count {
        return true
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return workingSetSignals.count >= count
  }

  func addDomain(identifier: String, displayName: String) async throws {
    let reader = ItemStoreReader(url: storeDirectory.appendingPathComponent("\(identifier).sqlite"))
    let count = try? reader.itemCount()
    state.withLock { state in
      state.adds.append(
        Add(identifier: identifier, displayName: displayName, itemCountAtAdd: count))
      state.domains.append(identifier)
    }
  }

  func domainIdentifiers() async throws -> [String] {
    domains
  }

  var stabilizationCalls: [String] {
    state.withLock { $0.stabilizationCalls }
  }

  func setStates(_ states: [FileProviderDomainState]) {
    state.withLock { $0.states = states }
  }

  func domainStates() async throws -> [FileProviderDomainState] {
    state.withLock { state in
      if state.states.isEmpty {
        return state.domains.map {
          FileProviderDomainState(
            identifier: $0,
            displayName: $0,
            userEnabled: true,
            finderPath: nil
          )
        }
      }
      return state.states
    }
  }

  func waitForStabilization(identifier: String, timeout _: TimeInterval) async throws {
    state.withLock { state in
      state.stabilizationCalls.append(identifier)
      state.events.append("stabilize")
    }
    if let stabilizationError { throw stabilizationError }
  }

  func requestDownloadForItem(driveIdentifier _: String, itemIdentifier: String) async {
    state.withLock { $0.downloadRequests.append(itemIdentifier) }
  }

  func setLocalName(_ name: String?, forItem identifier: String) {
    state.withLock { state in
      if let name {
        state.localNames[identifier] = name
      } else {
        state.localNames.removeValue(forKey: identifier)
      }
    }
  }

  func localName(driveIdentifier _: String, itemIdentifier: String) async -> String? {
    state.withLock { $0.localNames[itemIdentifier] }
  }

  func signalErrorResolved(
    driveIdentifier: String,
    error: FileProviderResolvedError
  ) async {
    state.withLock {
      $0.resolvedSignals.append(ResolvedSignal(identifier: driveIdentifier, error: error))
    }
  }

  func evictItem(driveIdentifier _: String, itemIdentifier: String) async throws {
    state.withLock { $0.evictions.append(itemIdentifier) }
  }

  func reimportItems(driveIdentifier: String) async throws {
    let storeURL = storeDirectory.appendingPathComponent("\(driveIdentifier).sqlite")
    let reader = ItemStoreReader(url: storeURL)
    let marker = RebuildMarker(storeURL: storeURL)
    let record = Reimport(
      identifier: driveIdentifier,
      markerWasSet: marker.isSet,
      epoch: try? reader.anchor().epoch,
      itemCount: try? reader.itemCount()
    )
    let failure = state.withLock { state -> (any Error)? in
      state.reimports.append(record)
      guard state.reimportFailures > 0 else { return nil }
      state.reimportFailures -= 1
      return ItemStoreError.storeMissing(storeURL.path)
    }
    if let failure { throw failure }
  }

  /// One `reimportItems` call, with the state of the store and the rebuild
  /// marker at the moment it ran (CONF-12).
  struct Reimport: Sendable, Equatable {
    let identifier: String
    let markerWasSet: Bool
    let epoch: UInt64?
    let itemCount: Int?
  }

  func removeDomain(identifier: String) {
    state.withLock { state in
      state.domains.removeAll { $0 == identifier }
      state.states.removeAll { $0.identifier == identifier }
    }
  }
}

/// A clock tests move by hand, so the 30-second download rule takes no time.
final class ManualKumoClock: KumoClock, @unchecked Sendable {
  private struct Sleeper {
    let id: UUID
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var now: Date
    var sleepers: [Sleeper] = []
  }

  private let state: Mutex<State>

  init(now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
    state = Mutex(State(now: now))
  }

  var now: Date {
    state.withLock { $0.now }
  }

  /// Wakes when `advance` reaches the deadline. Cancelling the task ends the
  /// sleep with `CancellationError`, as `Task.sleep` does on the system clock.
  func sleep(for interval: TimeInterval) async throws {
    let deadline = now.addingTimeInterval(interval)
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        enum Start { case sleep, wake, cancel }
        let start = state.withLock { state -> Start in
          if Task.isCancelled { return .cancel }
          if state.now >= deadline { return .wake }
          state.sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
          return .sleep
        }
        switch start {
        case .sleep: break
        case .wake: continuation.resume()
        case .cancel: continuation.resume(throwing: CancellationError())
        }
      }
    } onCancel: {
      let cancelled = state.withLock { state -> Sleeper? in
        guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return nil }
        return state.sleepers.remove(at: index)
      }
      cancelled?.continuation.resume(throwing: CancellationError())
    }
  }

  var sleeperCount: Int {
    state.withLock { $0.sleepers.count }
  }

  /// The sleepers that wake exactly when the clock moves `interval` forward:
  /// timers of that length started since the last `advance`.
  func sleeperCount(wakingAfter interval: TimeInterval) -> Int {
    state.withLock { state in
      let deadline = state.now.addingTimeInterval(interval)
      return state.sleepers.count { abs($0.deadline.timeIntervalSince(deadline)) < 0.001 }
    }
  }

  func advance(by interval: TimeInterval) {
    let due = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
      state.now = state.now.addingTimeInterval(interval)
      let ready = state.sleepers.filter { $0.deadline <= state.now }
      state.sleepers.removeAll { $0.deadline <= state.now }
      return ready.map(\.continuation)
    }
    for continuation in due {
      continuation.resume()
    }
  }
}

final class RecordingSessionStore: SessionStore, @unchecked Sendable {
  private struct State {
    var tokens: [MegaHandle: String] = [:]
  }

  private let state = Mutex(State())

  func save(token: String, for userHandle: MegaHandle) throws {
    state.withLock { state in
      state.tokens[userHandle] = token
    }
  }

  func token(for userHandle: MegaHandle) throws -> String? {
    state.withLock { $0.tokens[userHandle] }
  }

  func delete(for userHandle: MegaHandle) throws {
    _ = state.withLock { state in
      state.tokens.removeValue(forKey: userHandle)
    }
  }
}

final class RecordingMegaFactory: MegaFactory, @unchecked Sendable {
  private struct State {
    var made: [String] = []
    var discarded: [String] = []
  }

  private let server: FakeMegaServer
  private let fetchError: MegaError?
  private let state = Mutex(State())

  init(server: FakeMegaServer, fetchError: MegaError? = nil) {
    self.server = server
    self.fetchError = fetchError
  }

  var madeDomainIdentifiers: [String] {
    state.withLock { $0.made }
  }

  var discardedDomainIdentifiers: [String] {
    state.withLock { $0.discarded }
  }

  func makeMega(for domainIdentifier: String) -> any MegaProtocol {
    state.withLock { $0.made.append(domainIdentifier) }
    return FakeMega(server: server, fetchError: fetchError)
  }

  func discardMega(for domainIdentifier: String) {
    state.withLock { $0.discarded.append(domainIdentifier) }
  }
}

/// The failed-upload notifications the engine posted, so a test can show that
/// a normal answer (a collision, a rejected deletion, a missing item) posted
/// none.
func uploadFailureNotifications(_ harness: Harness) -> [NotificationEvent] {
  guard let notifier = harness.notifier as? RecordingNotifier else { return [] }
  return notifier.events.filter { event in
    if case .uploadFailed = event { return true }
    return false
  }
}

func makeTemporaryDirectory(_ name: String) throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("kumo-\(name)-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

// swiftlint:enable async_without_await

/// An async gate that keeps a working-set signal in flight until a test opens
/// it, so the test can show at most one signal per Drive.
final class SignalGate: @unchecked Sendable {
  private let state = Mutex<State>(State())

  private struct State {
    var open = true
    var waiters: [CheckedContinuation<Void, Never>] = []
  }

  func close() {
    state.withLock { $0.open = false }
  }

  func open() {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.open = true
      let waiters = state.waiters
      state.waiters.removeAll()
      return waiters
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  func waitIfClosed() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let ready = state.withLock { state -> Bool in
        if state.open {
          return true
        }
        state.waiters.append(continuation)
        return false
      }
      if ready {
        continuation.resume()
      }
    }
  }
}

/// Waits until a timer of `interval` sleeps on `clock`, so advancing by
/// `interval` wakes it. A test that advances first races the code under test:
/// a timer that starts after the advance still has its whole interval to go,
/// and nothing ends it. Waiting for any sleeper is not enough either, because
/// a timer of another length may be the one asleep.
func waitForTimer(
  _ clock: ManualKumoClock,
  of interval: TimeInterval,
  count: Int = 1,
  _ failure: Comment,
  timeout: TimeInterval = 10
) async throws {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if clock.sleeperCount(wakingAfter: interval) >= count {
      return
    }
    try await Task.sleep(for: .milliseconds(5))
  }
  Issue.record(failure)
  // Stop the test: advancing now would leave the call it waits on unfinished.
  throw TimerNeverStarted()
}

/// Thrown by `waitForTimer` after it records its failure.
struct TimerNeverStarted: Error {}

/// Moves `clock` past a timer of `interval` once that timer sleeps.
func advance(_ clock: ManualKumoClock, pastTimerOf interval: TimeInterval) async throws {
  try await waitForTimer(clock, of: interval, "no \(Int(interval))-second timer started")
  clock.advance(by: interval)
}

/// Waits until the working-set signal task sleeps for `delay`: 1 second before
/// a signal, or 60 between retries after five failures.
func waitForSignalSleeper(_ clock: ManualKumoClock, delay: TimeInterval = 1) async throws {
  try await waitForTimer(clock, of: delay, "the signal task never slept on the clock")
}
