import Foundation

/// The calls waiting on a run, and the progress their sinks receive.
extension AccountUploads {
  /// Waits for this item's upload, if one is running. `deleteItem` uses it so
  /// the Rubbish Bin holds the last save (ADR-0012).
  func awaitRunning(_ item: ItemIdentifier) async {
    while let run = running[item] {
      _ = await run.task.value
    }
  }

  func wait(
    item: ItemIdentifier,
    call: UUID,
    kind: MegaNodeKind,
    mega: any MegaProtocol,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> StoredItem {
    while true {
      guard var run = running[item] else {
        if let row = completed[item] { return row }
        if let row = try await claimFinishedMarker(item: item, mega: mega) { return row }
        throw UploadFailure.itemMissing
      }
      if run.sinks[call] == nil {
        run.sinks[call] = progress
        running[item] = run
      }
      let timeout = kind == .folder ? Self.contentlessTimeout : Self.uploadIdleTimeout
      do {
        let row: StoredItem = try await withCheckedThrowingContinuation { continuation in
          guard var current = running[item] else {
            continuation.resume(throwing: UploadFailure.superseded)
            return
          }
          current.waiters[call] = Waiter(
            continuation: continuation,
            lastProgress: clock.now
          )
          running[item] = current
          Task { [weak self] in
            await self?.watch(item: item, call: call, timeout: timeout)
          }
        }
        return row
      } catch UploadFailure.superseded {
        continue
      } catch {
        removeSink(item: item, call: call)
        throw error
      }
    }
  }

  private func claimFinishedMarker(
    item: ItemIdentifier,
    mega: any MegaProtocol
  ) async throws -> StoredItem? {
    let reader = ItemStoreReader(url: storeURL)
    guard let marker = try reader.unclaimedUpload(identifier: item) else { return nil }
    let node: MegaNode
    do {
      node = try await mega.node(marker.node.handle)
    } catch MegaError.nodeNotFound {
      try? ItemStoreWriter(url: storeURL).deleteUnclaimedUpload(identifier: item)
      return nil
    }
    let destination: ItemDestination =
      node.parent == (try? reader.rubbishHandle()) ? .trash : .parent(marker.parent)
    guard
      let row = try ItemStoreWriter(url: storeURL).claimUnclaimedUpload(
        identifier: item,
        node: node,
        parent: destination.parentIdentifier,
        inTrash: destination == .trash,
        now: clock.now)
    else {
      return nil
    }
    completed[item] = row
    await callbacks.storeDidChange()
    return row
  }

  /// Fails a call that has seen no increasing byte count for its timeout. The
  /// run and the SDK transfer carry on so the system's retry can attach.
  private func watch(item: ItemIdentifier, call: UUID, timeout: TimeInterval) async {
    while true {
      guard let run = running[item], let waiter = run.waiters[call] else { return }
      let remaining =
        waiter.lastProgress.addingTimeInterval(timeout).timeIntervalSince(clock.now)
      if remaining <= 0 {
        expire(item: item, call: call)
        return
      }
      do {
        try await clock.sleep(for: remaining)
      } catch {
        return
      }
    }
  }

  private func expire(item: ItemIdentifier, call: UUID) {
    guard var run = running[item], let waiter = run.waiters.removeValue(forKey: call) else {
      return
    }
    run.sinks.removeValue(forKey: call)
    running[item] = run
    waiter.continuation.resume(throwing: UploadFailure.serverUnreachable)
    logger?.warning("app upload call timed out", .identifier(item.hex))
  }

  func noteProgress(
    item: ItemIdentifier,
    run id: UUID,
    value: MegaTransferProgress
  ) {
    guard var run = running[item], run.id == id else {
      updateResumedHistory(item: item, value: value)
      return
    }
    let advanced = value.transferred > run.lastTransferred
    if advanced {
      run.lastTransferred = value.transferred
      run.lastProgress = clock.now
      for key in run.waiters.keys {
        run.waiters[key]?.lastProgress = clock.now
      }
    }
    run.total = value.total
    for sink in run.sinks.values {
      sink(value)
    }
    running[item] = run
  }

  private func updateResumedHistory(item: ItemIdentifier, value: MegaTransferProgress) {
    guard var info = resumedInfo[item], value.transferred > info.transferred else { return }
    info.transferred = value.transferred
    resumedInfo[item] = info
  }

  func removeSink(item: ItemIdentifier, call: UUID) {
    guard var run = running[item] else { return }
    run.sinks.removeValue(forKey: call)
    running[item] = run
  }
}
