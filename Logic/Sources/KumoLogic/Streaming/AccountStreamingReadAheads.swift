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
    let requested = max(offset + length, start + 1)
    // The system asks for a range whose length is a multiple of the
    // alignment, except at the end of the file
    // (`NSFileProviderReplicatedExtension.h`, the fetchPartialContents doc).
    let aligned = ((requested + alignment - 1) / alignment) * alignment
    return start..<min(aligned, size)
  }

  /// The end the system accepts for a fetched range: a multiple of the call's
  /// alignment, or the file's size at EOF.
  static func alignedEnd(_ fetched: Int64, alignment: Int64, size: Int64) -> Int64 {
    let value = min(fetched, size)
    guard value < size else { return value }
    return (value / alignment) * alignment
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
    alignment: Int64,
    mega: any MegaProtocol
  ) throws -> UUID {
    let cache = try cache(for: item, handle: handle, size: size)
    let window = StreamWindow(target: min(range.upperBound + Self.windowBytes, size))
    let id = UUID()
    let token = MegaStreamToken()
    let regionStart = range.lowerBound
    let readAhead = StreamReadAhead(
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
      lastReturnedEnd: regionStart,
      alignment: alignment
    )
    readAheads[id] = readAhead
    order.append(id)
    startPump(id)
    return id
  }

  /// Starts a read-ahead's one pump, unless one already runs or the window is
  /// fetched. A call that extends a finished window restarts it.
  private func startPump(_ id: UUID) {
    guard var readAhead = readAheads[id], readAhead.pump == nil,
      !readAhead.window.isStopped
    else { return }
    let plan = StreamPumpPlan(
      id: id,
      cache: readAhead.cache,
      window: readAhead.window,
      handle: readAhead.handle,
      regionStart: readAhead.regionStart,
      size: readAhead.size,
      token: readAhead.token
    )
    let mega = readAhead.mega
    readAhead.pump = Task { [weak self] in
      await self?.pump(plan, mega: mega)
      await self?.pumpFinished(id)
    }
    readAheads[id] = readAhead
  }

  /// The pump returned. A call that extended the window while it ran, or
  /// after it, gets a new pump; otherwise the read-ahead waits for its next
  /// call.
  private func pumpFinished(_ id: UUID) {
    guard var readAhead = readAheads[id] else { return }
    readAhead.pump = nil
    readAheads[id] = readAhead
    restartPumpIfNeeded(id)
  }

  private func restartPumpIfNeeded(_ id: UUID) {
    guard let readAhead = readAheads[id], readAhead.pump == nil,
      !readAhead.window.isStopped
    else { return }
    let fetched = readAhead.cache.contiguousEnd(from: readAhead.regionStart)
    if fetched < min(readAhead.window.target, readAhead.size) {
      startPump(id)
    }
  }

  /// One `startStreaming` read at a time per read-ahead, so eight read-aheads
  /// hold eight stream reads of the SDK's sixteen
  /// (`docs/research/mega-streaming.md`).
  func pump(_ plan: StreamPumpPlan, mega: any MegaProtocol) async {
    var attempts = 0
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
        attempts = 0
      } catch {
        guard !plan.window.isStopped else { return }
        // The SDK can end one read with API_EINCOMPLETE while MEGA is busy;
        // MEGA's URLs stay cached for five minutes
        // (`docs/research/mega-streaming.md`), so the same range is read again
        // before the reader is given up on. Cancellation and every other
        // answer end the read-ahead at once.
        let retryable: Bool
        if case MegaError.mega(let code, _) = error, code == -13 {
          retryable = true
        } else {
          retryable = false
        }
        if retryable, attempts < Self.streamRetries {
          attempts += 1
          logger?.info(
            "retrying a streamed read",
            .identifier(plan.handle.hex),
            .count(Int(fetched)),
            .answer("attempt \(attempts)")
          )
          try? await Task.sleep(for: .milliseconds(300))
          continue
        }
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

  /// Registers a call on its read-ahead, waits for its range and answers the
  /// clone. A range the call has not received after 30 seconds fails while the
  /// read-ahead carries on (ADR-0018).
  func answerFromReadAhead(_ plan: StreamAnswerPlan) async throws -> StreamedContents {
    let id = plan.id
    let call = plan.call
    let range = plan.range
    let size = plan.size
    let alignment = plan.alignment
    readAheads[id]?.lastCallAt = clock.now
    readAheads[id]?.alignment = alignment
    readAheads[id]?.activeCalls.insert(call)
    readAheads[id]?.window.extend(to: min(range.upperBound + Self.windowBytes, size))
    restartPumpIfNeeded(id)
    scheduleWatchdog(id)
    defer { readAheads[id]?.activeCalls.remove(call) }

    do {
      try await CompletionRace.wait(timeout: Self.callTimeout, clock: clock) {
        try await plan.cache.wait(until: range, call: call)
      }
    } catch {
      if readAheads[id] != nil {
        // The call did reach the read-ahead, so its idle clock starts again.
        readAheads[id]?.lastCallAt = clock.now
        scheduleWatchdog(id)
      }
      if let failure = error as? StreamCache.Failure {
        switch failure {
        case .cancelled: throw StreamFailure.cancelled
        case .versionChanged: throw StreamFailure.versionChanged
        case .readFailed: throw StreamFailure.readFailed
        case .stopped: throw StreamFailure.stopped
        }
      }
      throw StreamFailure.noProgress
    }

    let returnedEnd = max(
      Self.alignedEnd(
        plan.cache.contiguousEnd(from: range.lowerBound),
        alignment: alignment,
        size: size
      ),
      range.upperBound
    )
    let path = try clone(cache: plan.cache, range: range.lowerBound..<returnedEnd)
    // Only a range the system received counts as returned, so a failed clone
    // leaves its bytes for the landing.
    if var updated = readAheads[id] {
      updated.lastReturnedEnd = max(updated.lastReturnedEnd, returnedEnd)
      readAheads[id] = updated
    }
    logger?.info(
      "served a streamed range",
      .identifier(plan.item.hex),
      .count(Int(range.lowerBound)),
      .count(Int(returnedEnd - range.lowerBound))
    )
    return StreamedContents(
      path: path,
      offset: range.lowerBound,
      length: returnedEnd - range.lowerBound,
      handle: plan.handle
    )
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
      // The system rounds its follow-up fetch out to the alignment, so the
      // landing names the aligned range: its end rounds down, and nothing
      // lands when that leaves no bytes.
      let end = Self.alignedEnd(
        readAhead.cache.contiguousEnd(from: readAhead.regionStart),
        alignment: readAhead.alignment,
        size: readAhead.size
      )
      if end > readAhead.lastReturnedEnd {
        await requestLanding(
          item: readAhead.item,
          handle: readAhead.handle,
          offset: readAhead.lastReturnedEnd,
          length: end - readAhead.lastReturnedEnd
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
      caches.removeValue(forKey: key)?.delete(reason: failure)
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
