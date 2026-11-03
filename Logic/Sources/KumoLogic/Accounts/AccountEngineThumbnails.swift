import Foundation

extension AccountEngine {
  /// A state that holds thumbnail requests back. ADR-0017 has a request wait
  /// instead of answering an error, so Finder keeps the file's icon rather than
  /// caching a failure it never asks about again.
  ///
  /// This ticket adds the app's start. Each Account-state ticket adds its own
  /// case here and releases it when its state clears.
  enum ThumbnailBlock: Sendable, Hashable {
    /// The Account has not signed in or resumed yet, so there is no MEGA client
    /// to fetch with and no store to read.
    case appStarting
  }

  /// Fetch the images a thumbnail call named, preview first and the thumbnail
  /// only when MEGA has no preview (ADR-0017). A request that arrives before the
  /// Account is ready waits here; it is answered once the state clears, or at
  /// once when the system cancels it.
  public func thumbnails(
    items: [ItemIdentifier],
    call: UUID
  ) async throws -> [ThumbnailImage] {
    let blocked = !thumbnailBlocks.isEmpty
    if blocked {
      logger?.info("app holds a thumbnail request until it can fetch")
    }
    guard await waitUntilThumbnailsAllowed(call: call) else {
      if blocked {
        logger?.info("app dropped a held thumbnail request the system cancelled")
      }
      throw ThumbnailFailure.cancelled
    }
    if blocked {
      logger?.info("app answered the held thumbnail request")
    }
    guard let mega, record != nil else {
      throw MegaError.notSignedIn
    }
    let reader = ItemStoreReader(url: storeURL(for: domainIdentifier))
    var results: [ItemIdentifier: ThumbnailImage] = [:]
    let rows = thumbnailRows(for: items, reader: reader, results: &results)
    // From here the call is marked as fetching, so a cancel goes to
    // `AccountThumbnails` instead of the pending set. A cancel that arrived
    // after the gate but before this line is still in the engine's set.
    if cancelledThumbnailCalls.remove(call) != nil {
      throw ThumbnailFailure.cancelled
    }
    fetchingThumbnailCalls.insert(call)
    defer { fetchingThumbnailCalls.remove(call) }
    for image in try await thumbnails.images(for: rows, call: call, mega: mega) {
      results[image.item] = image
      logThumbnailImage(image)
    }
    return items.compactMap { results[$0] }
  }

  /// The store rows for the call's files. An item without a file row keeps its
  /// own failure in `results` and is not fetched.
  private func thumbnailRows(
    for items: [ItemIdentifier],
    reader: ItemStoreReader,
    results: inout [ItemIdentifier: ThumbnailImage]
  ) -> [StoredItem] {
    var rows: [StoredItem] = []
    for item in items {
      do {
        guard let row = try reader.item(item) else {
          throw ThumbnailFailure.itemMissing
        }
        guard row.kind == .file else {
          throw ThumbnailFailure.notAFile
        }
        rows.append(row)
      } catch {
        results[item] = ThumbnailImage(
          item: item,
          kind: nil,
          data: nil,
          failure: String(describing: error)
        )
      }
    }
    return rows
  }

  private func logThumbnailImage(_ image: ThumbnailImage) {
    guard let kind = image.kind, let data = image.data else { return }
    logger?.info(
      "app fetched a thumbnail image",
      .identifier(image.item.hex),
      .answer(kind.rawValue),
      .count(data.count)
    )
  }

  /// Ends the call and drops its fetches (ADR-0017). A request held at the gate
  /// ends now rather than when the gate clears, so the app's socket worker and
  /// the extension's blocked read are released while the Account is not ready.
  public func cancelThumbnails(call: UUID) async {
    if let waiter = thumbnailWaiters.removeValue(forKey: call) {
      waiter.resume(returning: true)
      return
    }
    if fetchingThumbnailCalls.contains(call) {
      await thumbnails.cancel(call: call)
      return
    }
    // The request has not reached the engine yet. The gate consumes this
    // without suspending, so a cancel and a request cannot both miss it.
    cancelledThumbnailCalls.insert(call)
  }

  /// Returns false when the system cancelled the call before or while it waited.
  /// The cancel check and the park happen in one actor step with no suspension
  /// between them: a cancel either finds the waiter or leaves its id for the
  /// next check. Later Account-state tickets add their case to
  /// `ThumbnailBlock`; no other code changes.
  func waitUntilThumbnailsAllowed(call: UUID) async -> Bool {
    while true {
      if cancelledThumbnailCalls.remove(call) != nil {
        return false
      }
      guard !thumbnailBlocks.isEmpty else {
        return true
      }
      let cancelled = await withCheckedContinuation {
        (continuation: CheckedContinuation<Bool, Never>) in
        thumbnailWaiters[call] = continuation
      }
      if cancelled {
        return false
      }
    }
  }

  /// Clears one holding state and lets waiting requests try again. Each
  /// Account-state ticket calls this when its state clears.
  func releaseThumbnails(from block: ThumbnailBlock) {
    thumbnailBlocks.remove(block)
    guard thumbnailBlocks.isEmpty, !thumbnailWaiters.isEmpty else { return }
    let waiters = thumbnailWaiters
    thumbnailWaiters.removeAll()
    for waiter in waiters.values {
      waiter.resume(returning: false)
    }
  }
}
