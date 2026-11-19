import Foundation
import Synchronization

/// One streamed file's sparse cache: the bytes its read-aheads fetched, written
/// at their file offsets, and the callers waiting for a range. Appends run on
/// the MEGA client's callback thread; the engine reads and clones under the
/// same lock, so a clone never sees a half-written buffer. Read-aheads of the
/// same content version share one cache (ADR-0018).
final class StreamCache: @unchecked Sendable {
  enum Failure: Error, Equatable, CustomStringConvertible {
    /// The content version left the store, so the cache answers nothing more.
    case versionChanged
    /// The caller cancelled its own wait.
    case cancelled
    /// A MEGA read failed.
    case readFailed(String)
    /// The engine stopped the read-ahead: a file or Account limit, or a
    /// system cancel.
    case stopped

    var description: String {
      switch self {
      case .versionChanged: return "the file has a new version"
      case .cancelled: return "cancelled"
      case .readFailed(let reason): return "the stream failed: \(reason)"
      case .stopped: return "the streamed read stopped"
      }
    }
  }

  private struct Waiter {
    let call: UUID
    let range: Range<Int64>
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var file: FileHandle?
    /// Every contiguous range the cache holds, in file order.
    var extents: [Range<Int64>] = []
    var waiters: [UUID: Waiter] = [:]
    var failure: Failure?
    var closed = false
    /// Why close() resumed the waiters, so a late waiter reports the same
    /// cause as one that was already parked.
    var closedReason: Failure = .versionChanged
  }

  let item: ItemIdentifier
  let handle: MegaHandle
  let size: Int64
  let path: URL

  private let state = Mutex(State())
  private let logger: KumoLogger?

  init(
    item: ItemIdentifier,
    handle: MegaHandle,
    size: Int64,
    path: URL,
    logger: KumoLogger? = nil
  ) throws {
    self.logger = logger
    self.item = item
    self.handle = handle
    self.size = size
    self.path = path
    try FileManager.default.createDirectory(
      at: path.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    guard FileManager.default.createFile(atPath: path.path, contents: nil) else {
      throw StreamCache.Failure.readFailed("could not create \(path.path)")
    }
    let file = try FileHandle(forUpdating: path)
    state.withLock { $0.file = file }
  }

  /// Writes one buffer at its file offset. Returns false once the cache no
  /// longer accepts bytes, which ends the SDK read.
  func append(_ chunk: MegaStreamChunk) -> Bool {
    var ready: [CheckedContinuation<Void, any Error>] = []
    var refusal: String?
    let accepted = state.withLock { state -> Bool in
      guard state.failure == nil, !state.closed, let file = state.file else {
        refusal = state.failure.map { String(describing: $0) } ?? "closed"
        return false
      }
      do {
        try file.seek(toOffset: UInt64(chunk.offset))
        try file.write(contentsOf: chunk.data)
      } catch {
        state.failure = .readFailed(String(describing: error))
        ready = state.waiters.values.map(\.continuation)
        state.waiters.removeAll()
        refusal = String(describing: error)
        return false
      }
      Self.addExtent(
        chunk.offset..<(chunk.offset + Int64(chunk.data.count)),
        to: &state.extents
      )
      let satisfied = state.waiters.filter { StreamCache.holds(state.extents, $0.value.range) }
      for key in satisfied.keys {
        state.waiters.removeValue(forKey: key)
      }
      ready = satisfied.values.map(\.continuation)
      return true
    }
    for continuation in ready {
      continuation.resume()
    }
    if !accepted {
      logger?.error(
        "a streamed buffer was refused",
        .identifier(handle.hex),
        .count(Int(chunk.offset)),
        .answer(refusal ?? "?")
      )
    }
    return accepted
  }

  /// Waits until the cache holds every byte of `range`. A range whose start
  /// falls in a hole is never satisfied by bytes after the hole.
  func wait(until range: Range<Int64>, call: UUID) async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      var failure: Failure?
      var ready = false
      state.withLock { state in
        if let stored = state.failure {
          failure = stored
          return
        }
        if state.closed {
          failure = state.closedReason
          return
        }
        if StreamCache.holds(state.extents, range) {
          ready = true
          return
        }
        state.waiters[call] = Waiter(call: call, range: range, continuation: continuation)
      }
      if let failure {
        continuation.resume(throwing: failure)
      } else if ready {
        continuation.resume()
      }
    }
  }

  func cancel(call: UUID) {
    let waiter = state.withLock { $0.waiters.removeValue(forKey: call) }
    waiter?.continuation.resume(throwing: Failure.cancelled)
  }

  /// Fails every waiter, or only the calls named, without closing the cache:
  /// another read-ahead of the same version may still answer from it.
  func fail(_ failure: Failure, calls: Set<UUID>? = nil) {
    let ready = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
      if let calls {
        let waiters = calls.compactMap { state.waiters.removeValue(forKey: $0)?.continuation }
        return waiters
      }
      state.failure = state.failure ?? failure
      let waiters = state.waiters.values.map(\.continuation)
      state.waiters.removeAll()
      return waiters
    }
    for continuation in ready {
      continuation.resume(throwing: failure)
    }
  }

  /// Ends the cache: waiters fail with `reason`, later appends are refused.
  /// The file stays until the engine deletes it.
  func close(reason: Failure = .versionChanged) {
    let ready = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
      state.closed = true
      state.closedReason = reason
      let waiters = state.waiters.values.map(\.continuation)
      state.waiters.removeAll()
      return waiters
    }
    for continuation in ready {
      continuation.resume(throwing: reason)
    }
  }

  func delete(reason: Failure = .versionChanged) {
    close(reason: reason)
    state.withLock { state in
      try? state.file?.close()
      state.file = nil
    }
    try? FileManager.default.removeItem(at: path)
  }

  /// The end of the contiguous bytes that start at or below `start`, or
  /// `start` when the cache holds none of them.
  func contiguousEnd(from start: Int64) -> Int64 {
    state.withLock { state in
      Self.extent(
        containing: start,
        in: state.extents
      )?.upperBound ?? start
    }
  }

  func covers(_ range: Range<Int64>) -> Bool {
    state.withLock { state in
      StreamCache.holds(state.extents, range)
    }
  }

  /// Clones the whole sparse file to `destination`, once the range is held.
  /// The clone keeps the bytes at their offsets; the system takes the range it
  /// asked for and ignores the rest.
  func clone(range: Range<Int64>, to destination: URL) throws {
    try state.withLock { state in
      guard state.failure == nil, !state.closed else { throw Failure.versionChanged }
      guard StreamCache.holds(state.extents, range) else {
        throw Failure.readFailed("the range \(range) is not fetched")
      }
      try FileCloner.clone(from: path, to: destination)
    }
  }

  /// True when one contiguous extent covers the whole range: bytes after a
  /// hole never stand in for the bytes before it.
  private static func holds(_ extents: [Range<Int64>], _ range: Range<Int64>) -> Bool {
    guard range.lowerBound < range.upperBound else { return true }
    guard let extent = extent(containing: range.lowerBound, in: extents) else { return false }
    return extent.upperBound >= range.upperBound
  }

  private static func extent(
    containing offset: Int64,
    in extents: [Range<Int64>]
  ) -> Range<Int64>? {
    extents.first { offset >= $0.lowerBound && offset < $0.upperBound }
  }

  private static func addExtent(_ range: Range<Int64>, to extents: inout [Range<Int64>]) {
    var merged = range
    var rest: [Range<Int64>] = []
    for existing in extents {
      if existing.upperBound < merged.lowerBound || merged.upperBound < existing.lowerBound {
        rest.append(existing)
      } else {
        merged =
          min(existing.lowerBound, merged.lowerBound)..<max(existing.upperBound, merged.upperBound)
      }
    }
    rest.append(merged)
    extents = rest.sorted { $0.lowerBound < $1.lowerBound }
  }
}

/// The read-ahead's moving target: how far into the file its reader asked to
/// be fetched, and whether the read-ahead stopped. The pump reads it on the
/// client's thread; the engine extends it under the same lock.
final class StreamWindow: @unchecked Sendable {
  private struct State {
    var target: Int64
    var stopped = false
  }

  private let state: Mutex<State>

  init(target: Int64) {
    state = Mutex(State(target: target))
  }

  var target: Int64 {
    state.withLock { $0.target }
  }

  var isStopped: Bool {
    state.withLock { $0.stopped }
  }

  func extend(to value: Int64) {
    state.withLock { $0.target = max($0.target, value) }
  }

  func stop() {
    state.withLock { $0.stopped = true }
  }
}
