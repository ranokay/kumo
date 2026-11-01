import Foundation

/// One run's MEGA call, commit and claim release.
extension AccountUploads {
  func start(
    _ call: Call, callID: UUID, progress: @escaping @Sendable (MegaTransferProgress) -> Void
  )
    -> Run
  {
    let id = UUID()
    completed[call.item] = nil
    let token: MegaUploadToken? = call.kind == .file ? MegaUploadToken() : nil
    let claim = claims.begin(
      UploadClaims.Claim(
        item: call.item,
        generation: UUID(),
        oldHandle: call.oldHandle,
        parent: call.parentHandle,
        name: call.name,
        kind: call.kind,
        size: call.kind == .file ? call.stamp.size : nil
      ))
    let task = Task { [weak self] in
      guard let self else { return Result<StoredItem, any Error>.failure(UploadFailure.superseded) }
      return await self.perform(run: id, claim: claim, call: call, token: token)
    }
    return Run(
      id: id, stamp: call.stamp, task: task, token: token, mega: call.mega,
      sinks: [callID: progress])
  }

  func uploadNode(
    run id: UUID,
    call: Call,
    token: MegaUploadToken?
  ) async throws -> MegaNode {
    if call.kind == .folder {
      return try await call.mega.createFolder(named: call.name, in: call.parentHandle)
    }
    guard let stagedPath = call.stagedPath else {
      throw UploadFailure.invalidStagingPath
    }
    let node = try await call.mega.uploadFile(
      at: stagedPath, named: call.name, in: call.parentHandle,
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
    token: MegaUploadToken?
  ) async -> Result<StoredItem, any Error> {
    await pending.begin()
    do {
      let node = try await uploadNode(run: id, call: call, token: token)
      guard running[call.item]?.id == id else {
        await pending.end()
        return .failure(UploadFailure.superseded)
      }
      running[call.item] = nil
      let row = try ItemStoreWriter(url: storeURL).commitUpload(
        identifier: call.item,
        templateIdentifier: call.template,
        node: node,
        parent: call.parent,
        now: clock.now
      )
      if let stagedPath = call.stagedPath {
        try? FileManager.default.removeItem(at: stagedPath)
      }
      completed[call.item] = row
      await callbacks.storeDidChange()
      let held = claims.end(call.item, generation: claim)
      await pending.end()
      callbacks.releaseHeld(held)
      logger?.info(
        "app uploaded an item",
        .identifier(call.item.hex),
        .identifier(node.handle.hex),
        .count(Int(node.size ?? 0))
      )
      return .success(row)
    } catch {
      guard running[call.item]?.id == id else {
        await pending.end()
        return .failure(UploadFailure.superseded)
      }
      running[call.item] = nil
      let held = claims.end(call.item, generation: claim)
      await pending.end()
      callbacks.releaseHeld(held)
      logger?.error(
        "app upload failed",
        .identifier(call.item.hex),
        .error(error)
      )
      return .failure(error)
    }
  }
}
