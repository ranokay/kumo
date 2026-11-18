import Foundation

/// Why a read-ahead stopped, so a call still waiting on it fails with the
/// reason that fits.
enum StreamStopReason {
  case idle
  /// The file or Account limit, or a system cancel, stopped it.
  case interrupted
  case versionChanged
}

extension AccountStreaming {
  /// The range a call answers, clamped to the file. A range that starts past
  /// the last byte gets the file's last block aligned to the call's own
  /// alignment (`docs/research/fp-partial-content.md`).
  static func clampedRange(
    offset: Int64,
    length: Int64,
    size: Int64,
    alignment: Int64
  ) -> Range<Int64> {
    guard size > 0 else { return 0..<0 }
    guard offset < size else {
      return lastBlockStart(size: size, alignment: alignment)..<size
    }
    let start = max(0, (offset / alignment) * alignment)
    let end = min(max(offset + length, start + 1), size)
    return start..<end
  }

  static func lastBlockStart(size: Int64, alignment: Int64) -> Int64 {
    guard size > 0 else { return 0 }
    let aligned = (size / alignment) * alignment
    return aligned == size ? max(0, size - alignment) : aligned
  }

  /// The read-ahead a call joins: one whose window holds the call's start, or
  /// one whose cache already holds its whole range. Anything else starts one.
  func readAhead(
    item: ItemIdentifier,
    handle: MegaHandle,
    range: Range<Int64>
  ) -> UUID? {
    let candidates = order.compactMap { readAheads[$0] }.filter {
      $0.item == item && $0.handle == handle
    }
    if let windowed = candidates.first(where: {
      $0.regionStart <= range.lowerBound && range.lowerBound < min($0.window.target, $0.size)
    }) {
      return windowed.id
    }
    return candidates.first { $0.cache.covers(range) }?.id
  }

  func startReadAhead(
    item: ItemIdentifier,
    name: String,
    handle: MegaHandle,
    size: Int64,
    range: Range<Int64>,
    mega: any MegaProtocol
  ) throws -> UUID {
    let cache = try cache(for: item, handle: handle, size: size)
    let window = StreamWindow(target: min(range.upperBound + Self.windowBytes, size))
    let id = UUID()
    let token = MegaStreamToken()
    let regionStart = range.lowerBound
    var readAhead = StreamReadAhead(
      id: id,
      item: item,
      name: name,
      handle: handle,
      size: size,
      regionStart: regionStart,
      window: window,
      cache: cache,
      token: token,
      mega: mega,
      lastCallAt: clock.now,
      lastReturnedEnd: regionStart
    )
    let plan = StreamPumpPlan(
      id: id,
      cache: cache,
      window: window,
      handle: handle,
      regionStart: regionStart,
      size: size,
      token: token
    )
    readAhead.pump = Task { [weak self] in
      await self?.pump(plan, mega: mega)
    }
    readAheads[id] = readAhead
    order.append(id)
    return id
  }

  /// One `startStreaming` read at a time per read-ahead, so eight read-aheads
  /// hold eight stream reads of the SDK's sixteen
  /// (`docs/research/mega-streaming.md`).
  func pump(_ plan: StreamPumpPlan, mega: any MegaProtocol) async {
    while !plan.window.isStopped {
      let fetched = plan.cache.contiguousEnd(from: plan.regionStart)
      let target = min(plan.window.target, plan.size)
      guard fetched < target else { return }
      let length = min(Self.readBytes, target - fetched)
      do {
        try await mega.startStreaming(
          plan.handle,
          from: fetched,
          length: length,
          as: plan.token
        ) { chunk in
          guard !plan.window.isStopped else { return false }
          return plan.cache.append(chunk)
        }
      } catch {
        guard !plan.window.isStopped else { return }
        logger?.error(
          "a streamed read failed",
          .identifier(plan.handle.hex),
          .error(error)
        )
        readFailed(plan.id, failure: .readFailed(String(describing: error)))
        return
      }
    }
  }

  func scheduleWatchdog(_ id: UUID, after delay: TimeInterval? = nil) {
    guard let readAhead = readAheads[id] else { return }
    readAhead.watchdog?.cancel()
    let clock = self.clock
    let wait = delay ?? Self.idleTimeout
    let task = Task { [weak self] in
      do {
        try await clock.sleep(for: wait)
      } catch {
        return
      }
      guard let self else { return }
      await self.idleExpired(id)
    }
    readAheads[id]?.watchdog = task
  }

  func idleExpired(_ id: UUID) async {
    guard let readAhead = readAheads[id] else { return }
    guard readAhead.activeCalls.isEmpty else {
      scheduleWatchdog(id)
      return
    }
    let remaining = Self.idleTimeout - clock.now.timeIntervalSince(readAhead.lastCallAt)
    guard remaining <= 0 else {
      scheduleWatchdog(id, after: remaining)
      return
    }
    await stop(id, land: true)
  }

  /// Stops a read-ahead and, unless its content version went, lands the bytes
  /// it fetched beyond the last range it returned (ADR-0018).
  func stop(_ id: UUID, land: Bool, reason: StreamStopReason = .idle) async {
    guard let readAhead = readAheads.removeValue(forKey: id) else { return }
    order.removeAll { $0 == id }
    readAhead.window.stop()
    readAhead.watchdog?.cancel()
    readAhead.pump?.cancel()
    await readAhead.mega.cancelStreaming(readAhead.handle, as: readAhead.token)
    await readAhead.pump?.value
    switch reason {
    case .idle:
      // No call is waiting: the idle rule checked before stopping.
      break
    case .interrupted:
      readAhead.cache.fail(.stopped, calls: readAhead.activeCalls)
    case .versionChanged:
      readAhead.cache.fail(.versionChanged, calls: readAhead.activeCalls)
    }
    if land {
      let fetched = readAhead.cache.contiguousEnd(from: readAhead.regionStart)
      if fetched > readAhead.lastReturnedEnd {
        await requestLanding(
          item: readAhead.item,
          handle: readAhead.handle,
          offset: readAhead.lastReturnedEnd,
          length: fetched - readAhead.lastReturnedEnd
        )
      }
    }
    releaseCacheIfIdle(item: readAhead.item, handle: readAhead.handle)
  }

  /// Ends one read-ahead whose MEGA read failed. Its own calls fail; another
  /// read-ahead of the same file keeps its cache, and a pending landing keeps
  /// the bytes it still has to serve.
  func readFailed(_ id: UUID, failure: StreamCache.Failure) {
    guard let readAhead = readAheads.removeValue(forKey: id) else { return }
    order.removeAll { $0 == id }
    readAhead.window.stop()
    readAhead.watchdog?.cancel()
    let key = StreamCacheKey(item: readAhead.item, handle: readAhead.handle)
    guard let cache = caches[key] else { return }
    cache.fail(failure, calls: readAhead.activeCalls)
    let shared = readAheads.values.contains {
      $0.item == readAhead.item && $0.handle == readAhead.handle
    }
    let landing = landings.contains {
      $0.item == readAhead.item && $0.handle == readAhead.handle
    }
    if !shared && !landing {
      caches.removeValue(forKey: key)?.delete()
    }
  }

  /// A ninth read-ahead stops the one used least recently: first within the
  /// file, then across the Account (ADR-0018). The limit is the SDK's stream
  /// protection, so it holds even while that read-ahead has a call waiting.
  func makeRoom(item: ItemIdentifier) async {
    let perFile = order.filter { readAheads[$0]?.item == item }
    if perFile.count >= Self.perFileLimit, let victim = perFile.first {
      await stop(victim, land: true, reason: .interrupted)
    }
    if readAheads.count >= Self.perAccountLimit, let victim = order.first {
      await stop(victim, land: true, reason: .interrupted)
    }
  }
}
