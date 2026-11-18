import Foundation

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
  /// hold eight stream reads of the SDK's sixteen.
  func pump(_ plan: StreamPumpPlan, mega: any MegaProtocol) async {
    var failures = 0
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
        failures = 0
      } catch {
        guard !plan.window.isStopped else { return }
        // A dropped connection ends one read, not the reader: MEGA's URLs stay
        // cached for five minutes, so the same range is read again at once
        // (`docs/research/mega-streaming.md`).
        failures += 1
        if failures <= Self.streamRetries {
          logger?.info(
            "retrying a streamed read",
            .identifier(plan.handle.hex),
            .count(Int(fetched)),
            .count(failures)
          )
          try? await Task.sleep(for: .milliseconds(500))
          continue
        }
        logger?.error(
          "a streamed read failed",
          .identifier(plan.handle.hex),
          .error(error)
        )
        plan.cache.fail(.readFailed(String(describing: error)))
        readFailed(plan.id)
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
  func stop(_ id: UUID, land: Bool) async {
    guard let readAhead = readAheads.removeValue(forKey: id) else { return }
    order.removeAll { $0 == id }
    readAhead.window.stop()
    readAhead.watchdog?.cancel()
    readAhead.pump?.cancel()
    await readAhead.mega.cancelStreaming(readAhead.handle, as: readAhead.token)
    await readAhead.pump?.value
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

  func readFailed(_ id: UUID) {
    guard let readAhead = readAheads.removeValue(forKey: id) else { return }
    order.removeAll { $0 == id }
    readAhead.window.stop()
    readAhead.watchdog?.cancel()
    let key = StreamCacheKey(item: readAhead.item, handle: readAhead.handle)
    if let cache = caches.removeValue(forKey: key) {
      cache.delete()
    }
    releaseCacheIfIdle(item: readAhead.item, handle: readAhead.handle)
  }

  /// A ninth read-ahead stops the one used least recently: first within the
  /// file, then across the Account (ADR-0018).
  func makeRoom(item: ItemIdentifier) async {
    let perFile = order.filter { readAheads[$0]?.item == item }
    if perFile.count >= Self.perFileLimit, let victim = victim(in: perFile) {
      await stop(victim, land: true)
    }
    if readAheads.count >= Self.perAccountLimit, let victim = victim(in: order) {
      await stop(victim, land: true)
    }
  }

  func victim(in ids: [UUID]) -> UUID? {
    ids.first { readAheads[$0]?.activeCalls.isEmpty == true } ?? ids.first
  }
}
