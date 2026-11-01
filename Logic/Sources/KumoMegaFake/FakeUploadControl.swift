import Foundation
import Synchronization

/// Holds upload work so the engine's own-upload ordering is deterministic: a
/// file upload can park after its node change reached the feed and before its
/// call finishes, and a folder request can park before MEGA creates anything.
public final class FakeUploadControl: Sendable {
  private struct State {
    /// Park the next file upload after the tree change is emitted.
    var holdNextUpload = false
    var uploadsHeld = 0
    var uploadWaiters: [CheckedContinuation<Void, Never>] = []
    /// Folder names whose creation parks until the test releases them.
    var heldFolders: Set<String> = []
    var folderWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    var folderRequests: [String: Int] = [:]
  }

  private let state = Mutex(State())

  public init() {}

  /// Parks the next upload after its change batch, modelling MEGA reporting the
  /// node before the transfer finishes.
  public func holdNextUpload() {
    state.withLock { $0.holdNextUpload = true }
  }

  public func waitUntilUploadHeld(timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.uploadsHeld > 0 }) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  public func releaseUploads() {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.uploadsHeld = 0
      let waiters = state.uploadWaiters
      state.uploadWaiters.removeAll()
      return waiters
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  func waitIfUploadHeld() async {
    await withCheckedContinuation { continuation in
      let held = state.withLock { state -> Bool in
        guard state.holdNextUpload else { return false }
        state.holdNextUpload = false
        state.uploadsHeld += 1
        state.uploadWaiters.append(continuation)
        return true
      }
      if !held {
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
