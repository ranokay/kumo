import Foundation

/// Why a streamed range could not be answered. The router turns `.cancelled`
/// into the system's cancellation and every other case into a retryable
/// `serverUnreachable` with Kumo's reason (ADR-0018).
public enum StreamFailure: Error, Equatable, CustomStringConvertible {
  case notAFile
  case itemMissing
  case cancelled
  /// A call whose range had not arrived 30 seconds after it started. The
  /// read-ahead keeps going (ADR-0018).
  case noProgress
  /// The row now names another content version, so the read-ahead and its
  /// cache went.
  case versionChanged
  case stopped
  /// A MEGA read of this file failed. The calls retry; a reader of another
  /// version of the file is untouched.
  case readFailed

  public var description: String {
    switch self {
    case .notAFile: return "the item is not a file"
    case .itemMissing: return "the item is not in the store"
    case .cancelled: return "the streamed read was cancelled"
    case .noProgress: return "the streamed range did not arrive"
    case .versionChanged: return "the file has a new version"
    case .stopped: return "the streamed read stopped"
    case .readFailed: return "the streamed read failed"
    }
  }
}

/// The file a partial call answers from: Kumo's clone of the streamed cache
/// and the range the system should take from it.
public struct StreamedContents: Sendable, Equatable {
  public let path: URL
  public let offset: Int64
  public let length: Int64
  public let handle: MegaHandle

  public init(path: URL, offset: Int64, length: Int64, handle: MegaHandle) {
    self.path = path
    self.offset = offset
    self.length = length
    self.handle = handle
  }
}

/// One streamed file's cache and landing key.
struct StreamCacheKey: Hashable {
  let item: ItemIdentifier
  let handle: MegaHandle
}

/// One reader's read-ahead. Its cache is shared with the file's other
/// read-aheads of the same content version.
struct StreamReadAhead {
  let id: UUID
  let item: ItemIdentifier
  let name: String
  let handle: MegaHandle
  let size: Int64
  let regionStart: Int64
  let window: StreamWindow
  let cache: StreamCache
  let token: MegaStreamToken
  let mega: any MegaProtocol
  var lastCallAt: Date
  var lastReturnedEnd: Int64
  var activeCalls: Set<UUID> = []
  var pump: Task<Void, Never>?
  var watchdog: Task<Void, Never>?
}

/// What one pump of a read-ahead needs, so its signature stays short.
struct StreamPumpPlan: Sendable {
  let id: UUID
  let cache: StreamCache
  let window: StreamWindow
  let handle: MegaHandle
  let regionStart: Int64
  let size: Int64
  let token: MegaStreamToken
}

/// The bytes a stopped read-ahead still has to land, and the task that drops
/// them if the system never fetches them.
struct StreamLanding {
  let id: UUID
  let item: ItemIdentifier
  let handle: MegaHandle
  let offset: Int64
  let length: Int64
  var expiry: Task<Void, Never>?
}

/// An Account's read-aheads: one per reader of a file, at most four per file
/// and eight per Account, each fetching up to 16 MiB past its reader's last
/// range through `startStreaming` into a sparse cache file (ADR-0018).
public actor AccountStreaming {
  static let windowBytes: Int64 = 16 << 20
  static let readBytes: Int64 = 4 << 20
  static let perFileLimit = 4
  static let perAccountLimit = 8
  /// How long a read-ahead waits for another call before it stops.
  static let idleTimeout: TimeInterval = 30
  /// How long a call waits for its own range before it fails retryably.
  static let callTimeout: TimeInterval = 30
  /// How long a stopped read-ahead's cache waits for the system's landing
  /// fetch before it goes anyway.
  static let landingLifetime: TimeInterval = 60

  let domainIdentifier: String
  let cacheDirectory: URL
  let fileProvider: any FileProviderManaging
  let clock: any KumoClock
  let logger: KumoLogger?

  var caches: [StreamCacheKey: StreamCache] = [:]
  var readAheads: [UUID: StreamReadAhead] = [:]
  /// The read-aheads' use order, least recently used first.
  var order: [UUID] = []
  var landings: [StreamLanding] = []
  /// Calls the system cancelled before their request reached the engine.
  var cancelledCalls: Set<UUID> = []
  var accountEmail: String?

  public init(
    domainIdentifier: String,
    cacheDirectory: URL,
    fileProvider: any FileProviderManaging,
    clock: any KumoClock,
    logger: KumoLogger? = nil
  ) {
    self.domainIdentifier = domainIdentifier
    self.cacheDirectory = cacheDirectory
    self.fileProvider = fileProvider
    self.clock = clock
    self.logger = logger
  }

  public func setAccountEmail(_ email: String?) {
    accountEmail = email
  }

  /// Answers one partial call from the file's read-ahead. The range is clamped
  /// to the file and aligned to the call's own alignment; a range past the end
  /// gets the last aligned block, never a zero-length answer.
  public func partialContents(
    item: ItemIdentifier,
    call: UUID,
    offset: Int64,
    length: Int64,
    alignment: Int64,
    row: StoredItem,
    mega: any MegaProtocol
  ) async throws -> StreamedContents {
    guard row.kind == .file else { throw StreamFailure.notAFile }
    if cancelledCalls.remove(call) != nil { throw StreamFailure.cancelled }
    let size = max(row.size ?? 0, 0)
    var range = Self.clampedRange(
      offset: offset,
      length: length,
      size: size,
      alignment: max(alignment, 1)
    )
    // ADR-0018's whole-file rule covers the file, not the call's offset: a
    // file of 16 MiB or less comes back whole on its first call, even when
    // that call starts past the first byte.
    if size > 0, size <= Self.windowBytes {
      range = 0..<size
    }

    if let landed = try serveLanding(item: item, handle: row.handle, range: range) {
      return landed
    }

    let cache = try cache(for: item, handle: row.handle, size: size)
    let id: UUID
    if let existing = readAhead(item: item, handle: row.handle, range: range) {
      id = existing
    } else {
      // Make room before the new read-ahead starts a stream, so the Account
      // never holds more SDK stream reads than its limit allows (ADR-0018).
      await makeRoom(item: item)
      // A cancel can land while the engine makes room. There is no suspension
      // between here and the call's registration below, so a later cancel
      // finds it in `activeCalls`.
      if cancelledCalls.remove(call) != nil { throw StreamFailure.cancelled }
      id = try startReadAhead(
        item: item,
        name: row.name,
        handle: row.handle,
        size: size,
        range: range,
        mega: mega
      )
    }
    guard readAheads[id] != nil else { throw StreamFailure.stopped }
    order.removeAll { $0 == id }
    order.append(id)
    readAheads[id]?.lastCallAt = clock.now
    readAheads[id]?.activeCalls.insert(call)
    readAheads[id]?.window.extend(to: min(range.upperBound + Self.windowBytes, size))
    scheduleWatchdog(id)
    defer { readAheads[id]?.activeCalls.remove(call) }
    // A small file's range is already 0..<size, so its call waits for the
    // whole file; a larger one waits for its own range.
    let waitRange = range

    do {
      try await CompletionRace.wait(timeout: Self.callTimeout, clock: clock) {
        try await cache.wait(until: waitRange, call: call)
      }
    } catch {
      if readAheads[id] != nil {
        // The call did reach the read-ahead, so its idle clock starts again
        // and the read-ahead carries on (ADR-0018).
        readAheads[id]?.lastCallAt = clock.now
        scheduleWatchdog(id)
      }
      if let failure = error as? StreamCache.Failure {
        switch failure {
        case .cancelled: throw StreamFailure.cancelled
        case .versionChanged:
          // A cache closes for a new Version, and for a stopped read-ahead's
          // last cache. Only the first is a Version change; a call that
          // registers its waiter after an eviction must still retry.
          throw readAheads[id] == nil ? StreamFailure.stopped : StreamFailure.versionChanged
        case .readFailed: throw StreamFailure.readFailed
        case .stopped: throw StreamFailure.stopped
        }
      }
      throw StreamFailure.noProgress
    }

    let returnedEnd = min(max(cache.contiguousEnd(from: range.lowerBound), range.upperBound), size)
    let path = try clone(cache: cache, range: range.lowerBound..<returnedEnd)
    // Only a range the system actually received counts as returned, so a
    // failed clone leaves its bytes for the landing.
    if var updated = readAheads[id] {
      updated.lastReturnedEnd = max(updated.lastReturnedEnd, returnedEnd)
      readAheads[id] = updated
    }
    logger?.info(
      "served a streamed range",
      .identifier(item.hex),
      .count(Int(range.lowerBound)),
      .count(Int(returnedEnd - range.lowerBound))
    )
    return StreamedContents(
      path: path,
      offset: range.lowerBound,
      length: returnedEnd - range.lowerBound,
      handle: row.handle
    )
  }

  /// The system cancelled `call`: its range fails as cancelled and the
  /// read-ahead that served it stops and lands (ADR-0018).
  public func cancel(call: UUID, item: ItemIdentifier) async {
    cancelledCalls.insert(call)
    for (id, readAhead) in readAheads where readAhead.item == item {
      readAhead.cache.cancel(call: call)
      if readAhead.activeCalls.contains(call) {
        await stop(id, land: true, reason: .interrupted)
        return
      }
    }
  }

  /// The Transfers rows: one "Streaming" row per file with a running
  /// read-ahead, with the bytes fetched and no total.
  public func transfers() -> [LiveTransfer] {
    Dictionary(grouping: readAheads.values, by: \.item)
      .map { item, readAheads in
        let fetched = readAheads.reduce(Int64(0)) { total, readAhead in
          total
            + max(
              0,
              readAhead.cache.contiguousEnd(from: readAhead.regionStart)
                - readAhead.regionStart)
        }
        return LiveTransfer(
          account: accountEmail,
          item: item.hex,
          name: readAheads.first?.name ?? "",
          direction: .stream,
          transferred: fetched,
          total: 0,
          state: .streaming
        )
      }
      .sorted { $0.item < $1.item }
  }

  /// A new Version drops its read-aheads, its cache and its landing. A row a
  /// read cannot see right now (the feed re-keys it, or a write is in flight)
  /// says nothing about the version, so its read-ahead stays until the idle
  /// stop or its call's own retry settles it.
  public func pruneVersions(reader: ItemStoreReader) async {
    for id in Array(readAheads.keys) {
      guard let readAhead = readAheads[id] else { continue }
      let row: StoredItem?
      do {
        row = try reader.item(readAhead.item)
      } catch {
        continue
      }
      guard let row else { continue }
      guard row.handle == readAhead.handle else {
        let moved = (try? reader.item(handle: readAhead.handle))?.identifier.hex ?? "none"
        logger?.info(
          "dropped a read-ahead for another version",
          .identifier(readAhead.item.hex),
          .identifier(readAhead.handle.hex),
          .identifier(row.handle.hex),
          .identifier(moved)
        )
        await stop(id, land: false, reason: .versionChanged)
        continue
      }
    }
    for landing in landings {
      guard let row = try? reader.item(landing.item) else { continue }
      guard row.handle == landing.handle else {
        completeLanding(landing.id)
        releaseCacheIfIdle(item: landing.item, handle: landing.handle)
        continue
      }
    }
  }

  /// Drops every read-ahead, landing and cache. Sign-in, resume, a failed
  /// sign-in and Quit run it, because nothing about a stream outlives the
  /// process (ADR-0018). Sign Out and Remove Account must call it too.
  public func deleteAllCaches() async {
    for id in Array(readAheads.keys) {
      await stop(id, land: false)
    }
    for landing in landings {
      landing.expiry?.cancel()
    }
    landings.removeAll()
    for cache in caches.values {
      cache.delete()
    }
    caches.removeAll()
    try? FileManager.default.removeItem(at: cacheDirectory)
  }

  // MARK: - Tests

  /// The read-aheads of one file, for the logic tests.
  func readAheadCount(for item: ItemIdentifier) -> Int {
    readAheads.values.count { $0.item == item }
  }

  /// How far one file's cache holds contiguous bytes from `start`.
  func fetchedThrough(for item: ItemIdentifier, handle: MegaHandle, from start: Int64) -> Int64? {
    caches[StreamCacheKey(item: item, handle: handle)]?.contiguousEnd(from: start)
  }

  /// The landing requests still waiting for the system's fetch.
  func pendingLandingCount(for item: ItemIdentifier) -> Int {
    landings.count { $0.item == item }
  }
}
