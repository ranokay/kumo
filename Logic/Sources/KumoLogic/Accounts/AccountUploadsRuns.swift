import Foundation

/// One run's MEGA call, commit and claim release.
extension AccountUploads {
  func start(
    _ call: Call,
    callID: UUID,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void,
    after release: Task<Void, Never>? = nil
  ) -> Run {
    let id = UUID()
    completed[call.item] = nil
    let token: MegaUploadToken? = call.kind == .file ? MegaUploadToken() : nil
    let claim = claims.begin(
      UploadClaims.Claim(
        item: call.item,
        generation: UUID(),
        oldHandle: call.oldHandle,
        parent: call.parentHandle,
        name: call.targetName,
        kind: call.kind,
        size: call.kind == .file ? call.stamp.size : nil
      ))
    if call.kind == .file {
      sleepPrevention.uploadStarted()
    }
    let task = Task { [weak self] in
      guard let self else {
        return Result<StoredItem?, any Error>.failure(UploadFailure.superseded)
      }
      return await self.perform(
        run: id, claim: claim, call: call, token: token, after: release)
    }
    return Run(
      id: id,
      name: call.targetName,
      displayName: call.baseName,
      stamp: call.stamp,
      isResumed: false,
      task: task,
      token: token,
      path: call.stagedPath,
      mega: call.mega,
      sinks: [callID: progress],
      lastProgress: clock.now,
      lastTransferred: 0,
      total: call.kind == .file ? call.stamp.size : 0,
      resumedFrom: nil
    )
  }

  func uploadNode(
    run id: UUID,
    call: Call,
    token: MegaUploadToken?
  ) async throws -> MegaNode {
    if call.kind == .folder {
      return try await call.mega.createFolder(named: call.targetName, in: call.parentHandle)
    }
    guard let stagedPath = call.stagedPath else {
      throw UploadFailure.invalidStagingPath
    }
    let node = try await call.mega.uploadFile(
      at: stagedPath, named: call.targetName, in: call.parentHandle,
      as: token ?? MegaUploadToken()
    ) { [weak self] value in
      Task { await self?.noteProgress(item: call.item, run: id, value: value) }
    }
    // The SDK's last tick and the finish can race; deliver one final tick
    // before the run ends so Finder's bar completes.
    noteProgress(
      item: call.item,
      run: id,
      value: MegaTransferProgress(
        transferred: node.size ?? 0,
        total: node.size ?? 0
      )
    )
    return node
  }

  func perform(
    run id: UUID,
    claim: UUID,
    call: Call,
    token: MegaUploadToken?,
    after release: Task<Void, Never>?
  ) async -> Result<StoredItem?, any Error> {
    await pending.begin()
    await release?.value
    do {
      let node = try await uploadNode(run: id, call: call, token: token)
      return await finish(
        run: id, claim: claim, call: call, node: node, error: nil)
    } catch {
      return await finish(run: id, claim: claim, call: call, node: nil, error: error)
    }
  }

  // The commit's branches are the state machine's, not incidental complexity.
  // swiftlint:disable cyclomatic_complexity function_body_length
  /// Commits a finished run: a call waiting gets the row and one journal entry;
  /// no call waiting leaves a marker and no item. The run, claim and sleep
  /// assertion end either way.
  func finish(
    run id: UUID,
    claim: UUID,
    call: Call,
    node: MegaNode?,
    error: (any Error)?
  ) async -> Result<StoredItem?, any Error> {
    guard let current = running[call.item], current.id == id else {
      // A newer run replaced this one. Its waiters already moved to the newer
      // run, so this attempt only releases its own pending work and the claim
      // generation that run may have passed on.
      await pending.end()
      if call.kind == .file {
        sleepPrevention.uploadFinished()
      }
      let held = claims.end(call.item, generation: claim)
      callbacks.releaseHeld(held)
      return .failure(UploadFailure.superseded)
    }
    // The run's transfer has ended, so its resumed byte evidence must not leave
    // a phantom Transfers row behind.
    resumedInfo[call.item] = nil
    if call.stagedEdit != nil {
      return await finishStaged(
        run: id, claim: claim, call: call, node: node, error: error, current: current)
    }
    let hasWaiters = !current.waiters.isEmpty
    let waiters = current.waiters
    running[call.item] = nil
    let held = claims.end(call.item, generation: claim)
    if let error {
      await pending.end()
      if call.kind == .file {
        sleepPrevention.uploadFinished()
      }
      callbacks.releaseHeld(held)
      resume(waiters, result: .failure(error))
      logger?.error("app upload failed", .identifier(call.item.hex), .error(error))
      return .failure(error)
    }
    guard let node else {
      await pending.end()
      if call.kind == .file {
        sleepPrevention.uploadFinished()
      }
      callbacks.releaseHeld(held)
      resume(waiters, result: .failure(UploadFailure.superseded))
      return .failure(UploadFailure.superseded)
    }
    do {
      var row: StoredItem?
      var finishedName: String?
      if hasWaiters {
        let committed = try ItemStoreWriter(url: storeURL).commitUpload(
          identifier: call.item,
          node: node,
          parent: call.targetDestination.parentIdentifier,
          commit: .init(
            templateIdentifier: call.template, inTrash: call.targetDestination == .trash),
          now: clock.now
        )
        row = committed
        finishedName = committed.name
        if let stagedPath = call.stagedPath {
          try? FileManager.default.removeItem(at: stagedPath)
        }
        completed[call.item] = committed
        await callbacks.storeDidChange()
      } else {
        try ItemStoreWriter(url: storeURL).recordUnclaimed(
          identifier: call.item,
          templateIdentifier: call.template,
          parent: call.targetDestination.parentIdentifier,
          node: node,
          oldHandle: call.rowHandle,
          stamp: call.kind == .file ? call.stamp : nil,
          inTrash: call.targetDestination == .trash,
          now: clock.now
        )
        finishedName = node.name
        if call.template != nil {
          scheduleStraySweep(item: call.item, mega: call.mega)
        }
      }
      await pending.end()
      if call.kind == .file {
        sleepPrevention.uploadFinished()
      }
      // The upload's own node is already in the row, or in the marker a sweep
      // will claim. Replaying its feed change after a sweep would move the row
      // back out of the Trash.
      let owned = Set([node.handle, call.oldHandle, call.rowHandle].compactMap { $0 })
      callbacks.releaseHeld(held.filter { !owned.contains($0.node.handle) })
      // A notification is best effort: the call must not wait on the system's
      // notification service after MEGA has the upload.
      if call.kind == .file, let finishedName {
        history.record(
          TransferHistoryRow(
            account: accountEmail,
            item: call.item.hex,
            name: finishedName,
            direction: .upload,
            outcome: .finished,
            date: clock.now
          )
        )
        let notifier = notifier
        let account = accountEmail
        let date = clock.now
        Task {
          await notifier.notify(
            .finishedUpload(account: account, name: finishedName, date: date)
          )
        }
      }
      if hasWaiters, let row {
        resume(waiters, result: .success(row))
      }
      logger?.info(
        "app uploaded an item",
        .identifier(call.item.hex),
        .identifier(node.handle.hex),
        .count(Int(node.size ?? 0))
      )
      return .success(row)
    } catch {
      await pending.end()
      if call.kind == .file {
        sleepPrevention.uploadFinished()
      }
      callbacks.releaseHeld(held)
      resume(waiters, result: .failure(error))
      logger?.error("app upload failed", .identifier(call.item.hex), .error(error))
      return .failure(error)
    }
  }
  // swiftlint:enable cyclomatic_complexity function_body_length

  /// A staged edit's transfer finished. With a call waiting, the second check
  /// and the copy commit the edit; with none, the staged record waits for the
  /// system's retry (ADR-0012), which claims it.
  private func finishStaged(
    run _: UUID,
    claim: UUID,
    call: Call,
    node: MegaNode?,
    error: (any Error)?,
    current: Run
  ) async -> Result<StoredItem?, any Error> {
    let waiters = current.waiters
    running[call.item] = nil
    resumedInfo[call.item] = nil
    let held = claims.end(call.item, generation: claim)
    if let error {
      await pending.end()
      sleepPrevention.uploadFinished()
      callbacks.releaseHeld(held)
      resume(waiters, result: .failure(error))
      logger?.error("app staged upload failed", .identifier(call.item.hex), .error(error))
      return .failure(error)
    }
    guard let node else {
      await pending.end()
      sleepPrevention.uploadFinished()
      callbacks.releaseHeld(held)
      resume(waiters, result: .failure(UploadFailure.superseded))
      return .failure(UploadFailure.superseded)
    }
    guard let record = call.stagedEdit else {
      await pending.end()
      sleepPrevention.uploadFinished()
      callbacks.releaseHeld(held)
      resume(waiters, result: .failure(UploadFailure.itemMissing))
      return .failure(UploadFailure.itemMissing)
    }
    try? ItemStoreWriter(url: storeURL).setStagedHandle(name: record.name, handle: node.handle)
    guard !waiters.isEmpty else {
      // No call is waiting: the record and its node wait for the retry.
      await pending.end()
      sleepPrevention.uploadFinished()
      let owned = Set([node.handle, call.oldHandle].compactMap { $0 })
      callbacks.releaseHeld(held.filter { !owned.contains($0.node.handle) })
      logger?.info(
        "app finished a staged upload with no call", .identifier(call.item.hex))
      return .success(nil)
    }
    do {
      let staged =
        (try? ItemStoreReader(url: storeURL).stagedEdit(name: record.name))
        ?? record.with(stagedHandle: node.handle)
      // The item stays registered until the copy and its row are committed, so
      // a newer save or a delete waits instead of racing the older copy.
      let row = try await commitRegistered(call.item) {
        try await commitStaged(call, record: staged, mega: call.mega)
      }
      await pending.end()
      sleepPrevention.uploadFinished()
      let owned = Set([node.handle, call.oldHandle].compactMap { $0 })
      callbacks.releaseHeld(held.filter { !owned.contains($0.node.handle) })
      // A committed save enters the same 24-hour history as a creation. The
      // no-waiter path above records nothing: it only stages the node and
      // waits for the retry that commits it.
      history.record(
        TransferHistoryRow(
          account: accountEmail,
          item: call.item.hex,
          name: row.name,
          direction: .upload,
          outcome: .finished,
          date: clock.now
        )
      )
      resume(waiters, result: .success(row))
      logger?.info(
        "app committed a staged edit",
        .identifier(call.item.hex),
        .identifier(row.handle.hex)
      )
      return .success(row)
    } catch {
      await pending.end()
      sleepPrevention.uploadFinished()
      callbacks.releaseHeld(held)
      resume(waiters, result: .failure(error))
      logger?.error("app staged edit failed", .identifier(call.item.hex), .error(error))
      return .failure(error)
    }
  }

  func resume(_ waiters: [UUID: Waiter], result: Result<StoredItem, any Error>) {
    for waiter in waiters.values {
      waiter.continuation.resume(with: result)
    }
  }
}
