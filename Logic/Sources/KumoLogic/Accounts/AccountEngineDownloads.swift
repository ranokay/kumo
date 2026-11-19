import Foundation

extension AccountEngine {
  /// Downloads a file and hands back a clone of the bytes. A call that makes no
  /// progress for 30 seconds fails with `DownloadFailure.noProgress` while the
  /// SDK carries on (ADR-0013).
  public func download(
    item: ItemIdentifier,
    call: UUID,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> DownloadedContents {
    guard let mega, record != nil else {
      throw MegaError.notSignedIn
    }
    let reader = ItemStoreReader(url: storeURL(for: domainIdentifier))
    guard let row = try reader.item(item) else {
      throw DownloadFailure.itemMissing
    }
    let contents = try await downloads.download(
      item: item,
      call: call,
      row: row,
      mega: mega,
      progress: progress
    )
    logger?.info("downloaded a whole file", .identifier(item.hex))
    return contents
  }

  /// Cancels the download the call `call` is waiting on, throws away its staged
  /// bytes and fails that call with `DownloadFailure.cancelled` (ADR-0013).
  public func cancelDownload(item: ItemIdentifier, call: UUID) async {
    guard let mega else { return }
    await downloads.cancel(item: item, call: call, mega: mega)
  }

  /// Retries MEGA's pending connections. Every extension request calls this
  /// before it answers (#15).
  public func retryPendingConnections() async {
    guard let mega, record != nil else { return }
    try? await mega.retryPendingConnections()
  }

  /// Clears `error` on the Drive. The app calls it once it runs, so the
  /// extension's `serverUnreachable` answers get retried (ADR-0002).
  public func signalErrorResolved(_ error: FileProviderResolvedError) async {
    await fileProvider.signalErrorResolved(
      driveIdentifier: domainIdentifier,
      error: error
    )
  }

  /// Turns a downloaded item back into a Placeholder.
  public func evictItem(_ item: ItemIdentifier) async throws {
    try await fileProvider.evictItem(
      driveIdentifier: domainIdentifier,
      itemIdentifier: item.hex
    )
  }

  func observeDownloads(_ mega: any MegaProtocol) {
    // The client owns one stream; cancelling its iteration ends it, so reuse it.
    guard downloadObserver == nil else { return }
    downloadObserver = Task { [weak self] in
      for await completion in mega.downloadCompletions() {
        guard let self else { return }
        await self.downloads.landResumed(path: completion.path, handle: completion.handle)
      }
    }
  }
}
