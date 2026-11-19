import Foundation

extension AccountStreaming {
  func cache(
    for item: ItemIdentifier,
    handle: MegaHandle,
    size: Int64
  ) throws -> StreamCache {
    let key = StreamCacheKey(item: item, handle: handle)
    if let cache = caches[key] { return cache }
    let path = cacheDirectory.appendingPathComponent("\(item.hex)-\(handle.hex)")
    let cache = try StreamCache(
      item: item, handle: handle, size: size, path: path, logger: logger)
    caches[key] = cache
    return cache
  }

  func clone(cache: StreamCache, range: Range<Int64>) throws -> URL {
    let destination = cacheDirectory.appendingPathComponent(
      "Handoff/\(UUID().uuidString.lowercased())")
    try cache.clone(range: range, to: destination)
    return destination
  }

  /// The system's follow-up fetch for a landed range: served from the stopped
  /// read-ahead's cache, starting no new read-ahead and streaming nothing.
  func serveLanding(
    item: ItemIdentifier,
    handle: MegaHandle,
    range: Range<Int64>
  ) throws -> StreamedContents? {
    guard
      let index = landings.firstIndex(where: { landing in
        landing.item == item && landing.handle == handle
          && landing.offset <= range.lowerBound
          && range.upperBound <= landing.offset + landing.length
      })
    else {
      return nil
    }
    let key = StreamCacheKey(item: item, handle: handle)
    guard let cache = caches[key], cache.covers(range) else { return nil }
    let path = try clone(cache: cache, range: range)
    completeLanding(landings[index].id)
    releaseCacheIfIdle(item: item, handle: handle)
    return StreamedContents(
      path: path,
      offset: range.lowerBound,
      length: range.upperBound - range.lowerBound,
      handle: handle
    )
  }

  func requestLanding(
    item: ItemIdentifier,
    handle: MegaHandle,
    offset: Int64,
    length: Int64
  ) async {
    let id = UUID()
    landings.append(
      StreamLanding(
        id: id, item: item, handle: handle, offset: offset, length: length, expiry: nil))
    await fileProvider.requestDownloadForItem(
      driveIdentifier: domainIdentifier,
      itemIdentifier: item.hex,
      offset: offset,
      length: length
    )
    let clock = self.clock
    let task = Task { [weak self] in
      do {
        try await clock.sleep(for: Self.landingLifetime)
      } catch {
        return
      }
      guard let self else { return }
      await self.landingExpired(id)
    }
    if let index = landings.firstIndex(where: { $0.id == id }) {
      landings[index].expiry = task
    }
  }

  func landingExpired(_ id: UUID) {
    guard let landing = landings.first(where: { $0.id == id }) else { return }
    logger?.info(
      "dropped a streamed range the system never fetched", .identifier(landing.item.hex))
    completeLanding(id)
    releaseCacheIfIdle(item: landing.item, handle: landing.handle)
  }

  func completeLanding(_ id: UUID) {
    guard let index = landings.firstIndex(where: { $0.id == id }) else { return }
    let landing = landings.remove(at: index)
    landing.expiry?.cancel()
  }

  /// Deletes a file's cache once no read-ahead of that version runs and no
  /// landing still waits for the system's fetch. A served fetch clones the
  /// cache before it answers, so nothing can read the file at this point.
  func releaseCacheIfIdle(
    item: ItemIdentifier,
    handle: MegaHandle,
    reason: StreamCache.Failure = .versionChanged
  ) {
    guard !readAheads.values.contains(where: { $0.item == item && $0.handle == handle }) else {
      return
    }
    guard !landings.contains(where: { $0.item == item && $0.handle == handle }) else { return }
    let key = StreamCacheKey(item: item, handle: handle)
    caches.removeValue(forKey: key)?.delete(reason: reason)
  }
}
