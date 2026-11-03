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
  /// Account is ready waits here; it is answered once the state clears.
  public func thumbnails(
    items: [ItemIdentifier],
    call: UUID
  ) async throws -> [ThumbnailImage] {
    if !thumbnailBlocks.isEmpty {
      logger?.info("app holds a thumbnail request until it can fetch")
      await waitUntilThumbnailsAllowed()
      logger?.info("app answered the held thumbnail request")
    }
    guard let mega, record != nil else {
      throw MegaError.notSignedIn
    }
    let reader = ItemStoreReader(url: storeURL(for: domainIdentifier))
    var rows: [StoredItem] = []
    var results: [ItemIdentifier: ThumbnailImage] = [:]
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
    for image in try await thumbnails.images(for: rows, call: call, mega: mega) {
      results[image.item] = image
      if let kind = image.kind, let data = image.data {
        logger?.info(
          "app fetched a thumbnail image",
          .identifier(image.item.hex),
          .answer(kind.rawValue),
          .count(data.count)
        )
      }
    }
    return items.compactMap { results[$0] }
  }

  /// Ends the call and drops its fetches (ADR-0017).
  public func cancelThumbnails(call: UUID) async {
    await thumbnails.cancel(call: call)
  }

  /// Suspends while any state holds thumbnail requests. Later Account-state
  /// tickets add their case to `ThumbnailBlock`; no other code changes.
  func waitUntilThumbnailsAllowed() async {
    while !thumbnailBlocks.isEmpty {
      await withCheckedContinuation { continuation in
        thumbnailWaiters.append(continuation)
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
    for waiter in waiters {
      waiter.resume()
    }
  }
}
