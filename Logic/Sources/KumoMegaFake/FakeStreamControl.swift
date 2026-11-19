import Foundation
import KumoLogic
import Synchronization

/// Holds streamed reads and counts them, so a logic test controls when bytes
/// arrive and can show how many reads run at once. Every transition and
/// continuation registration happens under one lock, so a release or cancel
/// cannot slip between a check and the park.
public final class FakeStreamControl: Sendable {
  private struct Waiter {
    let handle: MegaHandle
    let continuation: CheckedContinuation<Bool, Never>
  }

  private struct State {
    var held: Set<MegaHandle> = []
    /// Reads a test held one at a time by `holdNextRead`.
    var heldNext: [MegaHandle: Int] = [:]
    var heldTokens: [MegaStreamToken: MegaHandle] = [:]
    var waiters: [MegaStreamToken: Waiter] = [:]
    var cancelled: Set<MegaStreamToken> = []
    var current = 0
    var maximum = 0
    var currentByHandle: [MegaHandle: Int] = [:]
    var maximumByHandle: [MegaHandle: Int] = [:]
    var started = 0
    /// Reads a test asked to fail, by handle and starting offset.
    var failedReads: [(handle: MegaHandle, offset: Int64)] = []
    /// The buffer size a read delivers, so a test can use sizes that are not
    /// a multiple of the system's alignment.
    var chunkBytes: Int64 = 1 << 20
    /// A pause between buffers, so a test can stop a read mid-way.
    var chunkPacingMilliseconds = 0
  }

  private let state = Mutex(State())

  public init() {}

  /// Parks every read of `handle` before its first buffer until `release`.
  public func hold(_ handle: MegaHandle) {
    state.withLock { _ = $0.held.insert(handle) }
  }

  /// Parks only the next read of `handle`, so a test can keep one reader
  /// waiting while another reader of the same file reads normally.
  public func holdNextRead(_ handle: MegaHandle) {
    state.withLock { $0.heldNext[handle, default: 0] += 1 }
  }

  public func release(_ handle: MegaHandle) {
    let waiters = state.withLock { state -> [CheckedContinuation<Bool, Never>] in
      state.held.remove(handle)
      let tokens = state.heldTokens.filter { $0.value == handle }.map(\.key)
      for token in tokens {
        state.heldTokens.removeValue(forKey: token)
      }
      let ready = state.waiters.filter { $0.value.handle == handle }
      for token in ready.keys {
        state.waiters.removeValue(forKey: token)
      }
      return ready.values.map(\.continuation)
    }
    for waiter in waiters {
      waiter.resume(returning: false)
    }
  }

  public func cancel(token: MegaStreamToken) async {
    await withCheckedContinuation { continuation in
      var parked: CheckedContinuation<Bool, Never>?
      state.withLock { state in
        state.cancelled.insert(token)
        parked = state.waiters.removeValue(forKey: token)?.continuation
      }
      parked?.resume(returning: true)
      continuation.resume()
    }
  }

  /// True when the read should stop. The decision and the park are one atomic
  /// step against `release` and `cancel`.
  func waitIfHeld(_ handle: MegaHandle, token: MegaStreamToken) async -> Bool {
    await withCheckedContinuation { continuation in
      var immediate: Bool?
      state.withLock { state in
        if state.cancelled.contains(token) {
          immediate = true
        } else if state.held.contains(handle) || state.heldTokens[token] != nil {
          state.waiters[token] = Waiter(handle: handle, continuation: continuation)
        } else {
          immediate = false
        }
      }
      if let immediate {
        continuation.resume(returning: immediate)
      }
    }
  }

  /// Makes the next read that starts at `offset` fail with MEGA's
  /// API_EINCOMPLETE, so a test can show one reader's failure leaving another
  /// reader's cache alone.
  public func failNextRead(_ handle: MegaHandle, at offset: Int64) {
    state.withLock { $0.failedReads.append((handle: handle, offset: offset)) }
  }

  func consumeFailure(handle: MegaHandle, offset: Int64) -> Bool {
    state.withLock { state in
      guard
        let index = state.failedReads.firstIndex(where: {
          $0.handle == handle && $0.offset == offset
        })
      else {
        return false
      }
      state.failedReads.remove(at: index)
      return true
    }
  }

  func startedRead(_ handle: MegaHandle, token: MegaStreamToken) {
    state.withLock { state in
      if let count = state.heldNext[handle], count > 0 {
        state.heldNext[handle] = count - 1
        state.heldTokens[token] = handle
      }
      state.started += 1
      state.current += 1
      state.maximum = max(state.maximum, state.current)
      let count = state.currentByHandle[handle, default: 0] + 1
      state.currentByHandle[handle] = count
      state.maximumByHandle[handle] = max(state.maximumByHandle[handle, default: 0], count)
    }
  }

  func finishedRead(_ handle: MegaHandle) {
    state.withLock { state in
      state.current = max(0, state.current - 1)
      state.currentByHandle[handle] = max(0, state.currentByHandle[handle, default: 0] - 1)
    }
  }

  /// Every streamed read the fake started since the test began.
  public var startedStreams: Int {
    state.withLock { $0.started }
  }

  /// The most reads that ran at once across the whole Account.
  public var maxConcurrentStreams: Int {
    state.withLock { $0.maximum }
  }

  /// The most reads of `handle` that ran at once.
  public func maxConcurrentStreams(for handle: MegaHandle) -> Int {
    state.withLock { $0.maximumByHandle[handle] ?? 0 }
  }

  public func setChunkBytes(_ bytes: Int64) {
    state.withLock { $0.chunkBytes = max(1, bytes) }
  }

  public func setChunkPacing(milliseconds: Int) {
    state.withLock { $0.chunkPacingMilliseconds = max(0, milliseconds) }
  }

  var chunkBytes: Int64 {
    state.withLock { $0.chunkBytes }
  }

  var chunkPacingMilliseconds: Int {
    state.withLock { $0.chunkPacingMilliseconds }
  }

  public func isHeld(_ handle: MegaHandle) -> Bool {
    state.withLock { $0.held.contains(handle) }
  }

  /// Waits, on wall time, until a read of `handle` parked at the hold.
  public func waitUntilHeld(_ handle: MegaHandle, timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let parked = state.withLock { state in
        state.waiters.values.contains { $0.handle == handle }
      }
      if parked { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }
}
