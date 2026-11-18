import Foundation

extension AccountEngine {
  /// Answers one partial call from the file's read-ahead (ADR-0018). The 30
  /// second call rule and the read-ahead's own stop live in `AccountStreaming`.
  public func partialContents(
    item: ItemIdentifier,
    call: UUID,
    offset: Int64,
    length: Int64,
    alignment: Int64
  ) async throws -> StreamedContents {
    guard let mega, record != nil else {
      throw MegaError.notSignedIn
    }
    let reader = ItemStoreReader(url: storeURL(for: domainIdentifier))
    guard let row = try reader.item(item) else {
      throw StreamFailure.itemMissing
    }
    return try await streaming.partialContents(
      item: item,
      call: call,
      offset: offset,
      length: length,
      alignment: alignment,
      row: row,
      mega: mega
    )
  }

  /// The system cancelled a partial call: its read-ahead stops and lands.
  public func cancelPartialContents(item: ItemIdentifier, call: UUID) async {
    await streaming.cancel(call: call, item: item)
  }

  /// The Streaming rows the Transfers surfaces show.
  public func streamingTransfers() async -> [LiveTransfer] {
    await streaming.transfers()
  }

  /// Drops read-aheads whose row moved to another content version, which the
  /// store write for a new Version runs after.
  func pruneStreamVersions() async {
    await streaming.pruneVersions(
      reader: ItemStoreReader(url: storeURL(for: domainIdentifier)))
  }

  /// A stream never survives a sign-in, a resume or a quit, so their sweeps
  /// delete every cache (ADR-0018).
  func sweepStreamCaches() async {
    await streaming.deleteAllCaches()
  }
}
