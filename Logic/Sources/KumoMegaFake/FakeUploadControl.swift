import Foundation
import KumoLogic
import Synchronization

/// Holds upload work so the engine's own-upload ordering is deterministic: a
/// file upload can park after its node change reached the feed and before its
/// call finishes, and a folder request can park before MEGA creates anything.
public final class FakeUploadControl: Sendable {
  private struct State {
    /// Park the next file upload after the tree change is emitted.
    var holdNextUpload = false
    var uploadsHeld = 0
    var uploadWaiters: [MegaUploadToken: CheckedContinuation<Bool, Never>] = [:]
    /// Park the next file upload before MEGA creates its node, so a cancel can
    /// stop it before anything reaches the tree.
    var holdNextBeforeNode = false
    var uploadsHeldBeforeNode = 0
    var uploadWaitersBeforeNode: [MegaUploadToken: CheckedContinuation<Bool, Never>] = [:]
    var cancelledUploads: Set<MegaUploadToken> = []
    var cancelCount = 0
    var uploadRequests: [String: Int] = [:]
    /// Every upload the server ran, in order, so a test can count them.
    var uploads: [String] = []
    /// The progress block of each running upload, by name, so a test can
    /// report a slow transfer without moving a file.
    var progress: [String: @Sendable (MegaTransferProgress) -> Void] = [:]
    /// How many server-side copies the server ran.
    var copyCount = 0
    /// The source handle of every server-side copy, in order.
    var copySources: [MegaHandle] = []
    /// Park the next server-side copy before it commits.
    var holdNextCopy = false
    var copiesHeld = 0
    var copyWaiters: [CheckedContinuation<Void, Never>] = []
    /// Errors the next uploads throw instead of committing, so a test can make
    /// a call fail with an error MEGA itself would answer.
    var queuedFailures: [MegaError] = []
    /// Folder names whose creation parks until the test releases them.
    var heldFolders: Set<String> = []
    var folderWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    var folderRequests: [String: Int] = [:]
  }

  private let state = Mutex(State())

  public init() {}

  /// Makes the next `count` uploads throw `error` before they create a node.
  public func failNextUploads(with error: MegaError, count: Int = 1) {
    state.withLock { state in
      for _ in 0..<max(0, count) {
        state.queuedFailures.append(error)
      }
    }
  }

  func nextFailure() -> MegaError? {
    state.withLock { $0.queuedFailures.popLast() }
  }

  /// Parks the next upload after its change batch, modelling MEGA reporting the
  /// node before the transfer finishes.
  public func holdNextUpload() {
    state.withLock { $0.holdNextUpload = true }
  }

  /// Parks the next upload before it creates its node, so a cancel leaves
  /// MEGA's previous Version in place even in the fake.
  public func holdNextUploadBeforeNode() {
    state.withLock { $0.holdNextBeforeNode = true }
  }

  public func waitUntilUploadHeldBeforeNode(timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.uploadsHeldBeforeNode > 0 }) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  public func releaseUploads() {
    let waiters = state.withLock {
      state -> [MegaUploadToken: CheckedContinuation<Bool, Never>] in
      state.uploadsHeld = 0
      state.uploadsHeldBeforeNode = 0
      let waiters = state.uploadWaiters
      state.uploadWaiters.removeAll()
      let beforeNode = state.uploadWaitersBeforeNode
      state.uploadWaitersBeforeNode.removeAll()
      return waiters.merging(beforeNode, uniquingKeysWith: { first, _ in first })
    }
    for waiter in waiters.values {
      waiter.resume(returning: false)
    }
  }

  func waitIfUploadHeldBeforeNode(token: MegaUploadToken) async -> Bool {
    await withCheckedContinuation { continuation in
      var immediate: Bool?
      state.withLock { state in
        if state.cancelledUploads.contains(token) {
          immediate = true
        } else if state.holdNextBeforeNode {
          state.holdNextBeforeNode = false
          state.uploadsHeldBeforeNode += 1
          state.uploadWaitersBeforeNode[token] = continuation
        } else {
          immediate = false
        }
      }
      if let immediate {
        continuation.resume(returning: immediate)
      }
    }
  }

  public func waitUntilUploadHeld(timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.uploadsHeld > 0 }) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func waitIfUploadHeld(token: MegaUploadToken) async -> Bool {
    await withCheckedContinuation { continuation in
      var immediate: Bool?
      state.withLock { state in
        if state.cancelledUploads.contains(token) {
          immediate = true
        } else if state.holdNextUpload {
          state.holdNextUpload = false
          state.uploadsHeld += 1
          state.uploadWaiters[token] = continuation
        } else {
          immediate = false
        }
      }
      if let immediate {
        continuation.resume(returning: immediate)
      }
    }
  }

  /// Stops a parked upload, as the SDK's cancel token does. The node the fake
  /// already put in its tree stays; MEGA's own cancel would stop it earlier.
  public func cancel(_ token: MegaUploadToken) {
    let waiters = state.withLock {
      state -> [CheckedContinuation<Bool, Never>] in
      state.cancelledUploads.insert(token)
      state.cancelCount += 1
      var resumed: [CheckedContinuation<Bool, Never>] = []
      if let waiter = state.uploadWaiters.removeValue(forKey: token) {
        resumed.append(waiter)
      }
      if let waiter = state.uploadWaitersBeforeNode.removeValue(forKey: token) {
        resumed.append(waiter)
      }
      return resumed
    }
    for waiter in waiters {
      waiter.resume(returning: true)
    }
  }

  public var cancelledUploads: Int {
    state.withLock { $0.cancelCount }
  }

  public var heldUploads: Int {
    state.withLock { $0.uploadsHeld }
  }

  public func uploadRequests(named name: String) -> Int {
    state.withLock { $0.uploadRequests[name] ?? 0 }
  }

  func recordUpload(named name: String) {
    state.withLock { state in
      state.uploadRequests[name, default: 0] += 1
      state.uploads.append(name)
    }
  }

  /// Every upload the server ran, in order, so a test can count Kumo's own.
  public var uploadNames: [String] {
    state.withLock { $0.uploads }
  }

  func recordProgress(
    named name: String,
    _ handler: @escaping @Sendable (MegaTransferProgress) -> Void
  ) {
    state.withLock { $0.progress[name] = handler }
  }

  /// Reports bytes as a slow SDK transfer would.
  public func reportProgress(named name: String, transferred: Int64, total: Int64) {
    let handler = state.withLock { $0.progress[name] }
    handler?(MegaTransferProgress(transferred: transferred, total: total))
  }

  func clearProgress(named name: String) {
    state.withLock { _ = $0.progress.removeValue(forKey: name) }
  }

  /// How many copies the server ran, so a test can show an adopted one was
  /// not made twice.
  public var copyRequests: Int {
    state.withLock { $0.copyCount }
  }

  /// The source handle of every copy the server ran, so a test can assert what
  /// each copy was made from.
  public var copySourceHandles: [MegaHandle] {
    state.withLock { $0.copySources }
  }

  func recordCopy(source: MegaHandle) {
    state.withLock { state in
      state.copyCount += 1
      state.copySources.append(source)
    }
  }

  /// Parks the next server-side copy before it commits, so a newer save
  /// arrives while the older copy is still in flight.
  public func holdNextCopy() {
    state.withLock { $0.holdNextCopy = true }
  }

  public func waitUntilCopyHeld(timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.copiesHeld > 0 }) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  public func releaseCopies() {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.copiesHeld = 0
      let waiters = state.copyWaiters
      state.copyWaiters.removeAll()
      return waiters
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  func waitIfCopyHeld() async {
    await withCheckedContinuation { continuation in
      let hold = state.withLock { state -> Bool in
        guard state.holdNextCopy else { return false }
        state.holdNextCopy = false
        state.copiesHeld += 1
        state.copyWaiters.append(continuation)
        return true
      }
      if !hold {
        continuation.resume()
      }
    }
  }

  /// Parks a creation of `name` in `parent` until the test releases folder
  /// creations.
  public func holdCreateFolder(named name: String) {
    state.withLock { _ = $0.heldFolders.insert(name) }
  }

  public func waitUntilCreateFolderHeld(named name: String, timeout: TimeInterval = 10) async
    -> Bool
  {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ state in
        state.folderWaiters[name]?.isEmpty == false
      }) {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  public func releaseCreateFolders() {
    let waiters = state.withLock { state -> [String: [CheckedContinuation<Void, Never>]] in
      state.heldFolders.removeAll()
      defer { state.folderWaiters.removeAll() }
      return state.folderWaiters
    }
    for group in waiters.values {
      for waiter in group {
        waiter.resume()
      }
    }
  }

  public func createFolderRequests(named name: String) -> Int {
    state.withLock { $0.folderRequests[name] ?? 0 }
  }

  func waitIfCreateFolderHeld(named name: String) async {
    await withCheckedContinuation { continuation in
      let held = state.withLock { state -> Bool in
        state.folderRequests[name, default: 0] += 1
        guard state.heldFolders.contains(name) else { return false }
        state.folderWaiters[name, default: []].append(continuation)
        return true
      }
      if !held {
        continuation.resume()
      }
    }
  }
}
