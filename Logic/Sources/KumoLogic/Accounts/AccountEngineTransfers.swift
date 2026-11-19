import Foundation

/// The Transfers surface's engine side: what this Account is running, the calls
/// it failed, the user's Cancel, and the Drive's Retry (ADR-0012, ADR-0013).
extension AccountEngine {
  /// Everything the Transfers tab and window show for this Account.
  public func transfers() async -> AccountTransfers {
    let store = storeURL(for: domainIdentifier)
    let account = record?.email
    let failed = (try? ItemStoreReader(url: store).failedCalls()) ?? []
    var live = await uploads.transfers()
    live += await downloads.transfers()
    live += await streaming.transfers()
    return AccountTransfers(
      account: account,
      live: live,
      failed: failed.map { call in
        FailedTransferInput(
          account: account,
          item: call.identifier.hex,
          name: call.name,
          reason: call.reason,
          code: call.code,
          cancelled: call.cancelled,
          date: call.failedAt
        )
      },
      history: history.recent(now: clock.now)
    )
  }

  /// Cancel on an upload: stops the SDK transfer, loses its progress and fails
  /// the call and its retries with `cannotSynchronize`, "Upload cancelled"
  /// (ADR-0013). No notification posts.
  public func cancelUpload(item: ItemIdentifier) async -> Bool {
    let store = storeURL(for: domainIdentifier)
    let writer = try? ItemStoreWriter(url: store)
    if let cancelled = await uploads.cancel(item: item) {
      // A save that arrived while the cancel ran owns the item now. Its
      // content stamp is newer, so Cancel must not overwrite its state.
      let reader = ItemStoreReader(url: store)
      if let pending = try? reader.pendingUpload(identifier: item),
        let pendingStamp = pending.stamp, let cancelledStamp = cancelled.stamp,
        pendingStamp != cancelledStamp
      {
        return true
      }
      _ = try? writer?.recordFailure(
        identifier: item,
        name: cancelled.name,
        reason: TransferFailure.uploadCancelledReason,
        code: .cannotSynchronize,
        consecutiveUnknown: 0,
        cancelled: true,
        stamp: cancelled.stamp,
        now: clock.now
      )
      return true
    }
    // A Waiting row with no transfer still gets the cancel gate. Its retries
    // fail with "Upload cancelled" until the file changes or the Drive retries.
    let reader = ItemStoreReader(url: store)
    guard let failure = try? reader.failedCall(identifier: item), !failure.cancelled else {
      return false
    }
    let pending = try? reader.pendingUpload(identifier: item)
    let row = try? reader.item(item)
    let kind = pending?.kind ?? row?.kind ?? .file
    let stamp: UploadStamp? =
      kind == .file ? (pending?.stamp ?? failure.stamp ?? .unknown) : .folder
    _ = try? writer?.recordFailure(
      identifier: item,
      name: failure.name,
      reason: TransferFailure.uploadCancelledReason,
      // The system still holds this call's waiting error; the Drive's Retry
      // signals it so the system tries the upload again. The record is
      // cancelled, so the model shows it as Failed "Upload cancelled".
      code: failure.code,
      consecutiveUnknown: 0,
      cancelled: true,
      stamp: stamp,
      now: clock.now
    )
    return true
  }

  /// Cancel on a download the user opened: cancels the SDK download, throws its
  /// bytes away and fails the call with `cancelled`, which the extension answers
  /// with `NSUserCancelledError` (ADR-0013).
  public func cancelTransferDownload(item: ItemIdentifier) async {
    guard let mega else { return }
    await downloads.cancel(item: item, mega: mega)
  }

  /// The Drive's Retry: clears this Drive's final records, the cancel gate and
  /// the unknown-error counts included, then signals the Drive alone. Another
  /// Account's rows stay put.
  public func retryFailedUploads() async -> Int {
    let cleared =
      (try? ItemStoreWriter(url: storeURL(for: domainIdentifier)).clearFailedUploads()) ?? []
    guard !cleared.isEmpty else { return 0 }
    var signalled: Set<FileProviderResolvedError> = []
    for call in cleared {
      guard let error = call.code.resolvedError, signalled.insert(error).inserted else {
        continue
      }
      await fileProvider.signalErrorResolved(driveIdentifier: domainIdentifier, error: error)
    }
    return cleared.count
  }

  /// Takes the mapping a call's failure produced, if the engine recorded one.
  /// The entry is consumed so a long-lived engine keeps no per-call state.
  public nonisolated func takeFailureMapping(_ call: UUID) -> TransferFailureMapping? {
    failureMappings.withLock { $0.removeValue(forKey: call) }
  }

  /// The record the engine wrote for the item's latest failed call, if any.
  public nonisolated func failureRecord(_ item: ItemIdentifier) -> FailedCall? {
    try? ItemStoreReader(url: storeURL(for: domainIdentifier)).failedCall(identifier: item)
  }

  /// Records one failed call for its item and, when the failure is final and
  /// the user did not cancel it, posts the failed-upload notification.
  func noteFailure(
    item: ItemIdentifier,
    name: String,
    stagedPath: URL?,
    kind: MegaNodeKind,
    call: UUID?,
    error: any Error
  ) async {
    // A collision, a rejected deletion and a missing item are the answers
    // ADR-0005 gives; they are not failed uploads the user retries, so they
    // leave no Failed row and post no notification.
    if Self.isNormalAnswer(error) { return }
    let store = storeURL(for: domainIdentifier)
    let reader = ItemStoreReader(url: store)
    let existing = try? reader.failedCall(identifier: item)
    if let upload = error as? UploadFailure, upload == .cancelledByUser {
      // A save that arrived while the cancel ran wrote a newer pending stamp;
      // its state owns the item and the cancelled call must not overwrite it.
      let pending = try? reader.pendingUpload(identifier: item)
      let offered: UploadStamp? =
        kind == .file ? stagedPath.flatMap(Self.uploadStamp) : .folder
      if let pendingStamp = pending?.stamp, let offered, pendingStamp != offered {
        return
      }
    }
    if let upload = error as? UploadFailure, upload == .cancelledByUser,
      existing?.cancelled == true
    {
      // Cancel wrote the record with the content the call held; a later save
      // must not be gated by the newer stamp.
      if let call {
        let mapping = TransferFailure.mapping(for: error)
        failureMappings.withLock { $0[call] = mapping }
      }
      return
    }
    let mapping = TransferFailure.mapping(
      for: error, previousUnknown: existing?.consecutiveUnknown ?? 0)
    if let call {
      failureMappings.withLock { $0[call] = mapping }
    }
    let stamp: UploadStamp? = kind == .file ? stagedPath.flatMap(Self.uploadStamp) : .folder
    let saved = try? ItemStoreWriter(url: store).recordFailure(
      identifier: item,
      name: name,
      reason: mapping.reason,
      code: mapping.code,
      consecutiveUnknown: mapping.consecutiveUnknown,
      cancelled: mapping.cancelled,
      stamp: mapping.cancelled ? stamp : nil,
      now: clock.now
    )
    if saved?.code == .cannotSynchronize, saved?.cancelled == false {
      await notifier.notify(
        .uploadFailed(
          account: record?.email, name: name, reason: mapping.reason, date: clock.now))
    }
  }

  static func isNormalAnswer(_ error: any Error) -> Bool {
    switch error {
    case UploadFailure.collision, UploadFailure.deletionRejected, UploadFailure.noSuchItem:
      return true
    case MegaError.nodeNotFound:
      return true
    default:
      return false
    }
  }

  /// A cancelled upload fails its retries until the file changes, the Drive is
  /// retried or the item is deleted. A retry with different content clears the
  /// gate, as ADR-0013 says ("until it is saved again").
  func clearCancelGate(
    item: ItemIdentifier,
    stagedPath: URL?,
    kind: MegaNodeKind
  ) throws {
    let store = storeURL(for: domainIdentifier)
    guard let failed = try? ItemStoreReader(url: store).failedCall(identifier: item),
      failed.cancelled
    else {
      return
    }
    let offered: UploadStamp? = kind == .file ? stagedPath.flatMap(Self.uploadStamp) : .folder
    if failed.matches(offered) {
      throw UploadFailure.cancelledByUser
    }
    try? ItemStoreWriter(url: store).clearFailure(identifier: item)
  }

  static func uploadStamp(at path: URL) -> UploadStamp? {
    guard
      let attributes = try? FileManager.default.attributesOfItem(atPath: path.path),
      let size = (attributes[.size] as? NSNumber)?.int64Value
    else {
      return nil
    }
    return UploadStamp(size: size, modified: attributes[.modificationDate] as? Date)
  }
}
