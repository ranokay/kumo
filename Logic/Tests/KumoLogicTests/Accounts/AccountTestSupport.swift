// The ports are async; these test doubles answer without suspension.
// swiftlint:disable async_without_await

import Foundation
import KumoLogic
import KumoMegaFake
import Synchronization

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
    var signalsInFlight = 0
    var maxSignalsInFlight = 0
    var failSignals = false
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

  func removeDomain(identifier: String) {
    state.withLock { state in
      state.domains.removeAll { $0 == identifier }
      state.states.removeAll { $0.identifier == identifier }
    }
  }
}

/// A clock tests move by hand, so the 30-second download rule takes no time.
final class ManualKumoClock: KumoClock, @unchecked Sendable {
  private struct State {
    var now: Date
    var sleepers: [(deadline: Date, continuation: CheckedContinuation<Void, any Error>)] = []
  }

  private let state = Mutex(State(now: Date(timeIntervalSince1970: 1_800_000_000)))

  var now: Date {
    state.withLock { $0.now }
  }

  func sleep(for interval: TimeInterval) async throws {
    let deadline = now.addingTimeInterval(interval)
    try await withCheckedThrowingContinuation { continuation in
      let ready = state.withLock { state -> Bool in
        if state.now >= deadline {
          return true
        }
        state.sleepers.append((deadline, continuation))
        return false
      }
      if ready {
        continuation.resume()
      }
    }
  }

  var sleeperCount: Int {
    state.withLock { $0.sleepers.count }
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
