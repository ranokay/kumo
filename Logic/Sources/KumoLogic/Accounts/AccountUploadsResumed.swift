import Foundation

/// The uploads the SDK carries on with after a restart. They have no call, so
/// each becomes a run with no sinks: a retry attaches to it, a newer save
/// cancels it, `deleteItem` waits for it, and a finish with no waiter leaves an
/// unclaimed marker (ADR-0012).
extension AccountUploads {
  func observeResumedUploads(_ mega: any MegaProtocol) {
    resumedObserver?.cancel()
    resumedObserver = Task { [weak self] in
      for await event in mega.resumedUploads() {
        guard let self else { return }
        await self.handleResumed(event, mega: mega)
      }
    }
  }

  func stopObserving() {
    resumedObserver?.cancel()
    resumedObserver = nil
  }

  /// Holds the node feed for every pending upload before the SDK says whether
  /// each one resumed. `finishResume` releases the claims that did not.
  func primePendingClaims() throws {
    let reader = ItemStoreReader(url: storeURL)
    guard let root = try reader.rootHandle() else { return }
    for pending in try reader.pendingUploads() where primed[pending.identifier] == nil {
      let parentHandle: MegaHandle
      if let parent = pending.parent, let row = try reader.item(parent) {
        parentHandle = row.handle
      } else {
        parentHandle = root
      }
      let staged = stagingURL.appendingPathComponent(pending.identifier.hex)
      let stamp = try? sourceStamp(staged)
      let row = try? reader.item(pending.identifier)
      let claim = claims.begin(
        UploadClaims.Claim(
          item: pending.identifier,
          generation: UUID(),
          oldHandle: row?.handle,
          parent: parentHandle,
          name: pending.name,
          kind: pending.kind,
          size: pending.kind == .file ? stamp?.size : nil,
          tracksReload: false
        ))
      primed[pending.identifier] = claim
    }
  }

  /// Ends the claims no resumed transfer took over, replaying what they held.
  func finishResume() {
    for (item, generation) in primed where running[item] == nil {
      let held = claims.end(item, generation: generation)
      callbacks.releaseHeld(held)
    }
    primed.removeAll()
  }

  /// Drops edit markers the reconcile no longer needs, keeping the ones an SDK
  /// resumed transfer still owns.
  func clearRecoveredEditMarkers() throws {
    try ItemStoreWriter(url: storeURL).clearEditMarkers(keeping: Set(running.keys))
  }

  private func handleResumed(
    _ event: MegaUploadResumption,
    mega: any MegaProtocol
  ) {
    switch event {
    case .started(let upload):
      resumedStarted(upload, mega: mega)
    case .progress(let path, let transferred, let total):
      guard let item = itemIdentifier(from: path) else { return }
      noteProgress(
        item: item,
        run: running[item]?.id ?? UUID(),
        value: MegaTransferProgress(transferred: transferred, total: total)
      )
    case .finished(let path, let node, let cancelled, let failure):
      guard let item = itemIdentifier(from: path) else { return }
      resumedFinished(
        item: item, node: node, cancelled: cancelled, failure: failure, mega: mega)
    }
  }

  // A resumed start builds the run and its claim without suspending.
  // swiftlint:disable:next function_body_length
  private func resumedStarted(_ upload: MegaActiveUpload, mega: any MegaProtocol) {
    guard let item = itemIdentifier(from: upload.path) else { return }
    // A call that reached the app first already has a run; the adapter's join
    // gives it the transfer and this event is only byte evidence.
    if running[item] != nil {
      resumedInfo[item] = ResumedInfo(
        name: upload.name,
        transferred: upload.transferred,
        total: upload.total,
        initialBytes: upload.transferred,
        running: true
      )
      return
    }
    let reader = ItemStoreReader(url: storeURL)
    let pending = try? reader.pendingUpload(identifier: item)
    let row = try? reader.item(item)
    let parent: ItemIdentifier?
    if let storedParent = pending?.parent ?? row?.parent {
      parent = storedParent
    } else {
      parent = (try? reader.item(handle: upload.parent))?.identifier
    }
    let name = pending?.name ?? upload.name
    let kind = pending?.kind ?? .file
    let stamp = kind == .file ? (try? sourceStamp(upload.path)) ?? .folder : .folder
    let oldHandle = row?.handle
    let claim = claims.begin(
      UploadClaims.Claim(
        item: item,
        generation: UUID(),
        oldHandle: oldHandle,
        parent: upload.parent,
        name: name,
        kind: kind,
        size: kind == .file ? stamp.size : nil
      ))
    if kind == .file {
      sleepPrevention.uploadStarted()
    }
    let call = Call(
      item: item,
      template: pending?.templateIdentifier,
      targetParent: parent,
      parentHandle: upload.parent,
      targetName: name,
      kind: kind,
      stagedPath: kind == .file ? upload.path : nil,
      stamp: stamp,
      oldHandle: oldHandle,
      mega: mega
    )
    let id = UUID()
    let task = Task { [weak self] in
      guard let self else {
        return Result<StoredItem?, any Error>.failure(UploadFailure.superseded)
      }
      return await self.performResumed(run: id, claim: claim, call: call)
    }
    running[item] = Run(
      id: id,
      name: name,
      stamp: stamp,
      task: task,
      token: nil,
      path: upload.path,
      mega: mega,
      lastProgress: clock.now,
      lastTransferred: upload.transferred,
      total: upload.total,
      resumedFrom: upload.transferred
    )
    resumedInfo[item] = ResumedInfo(
      name: name,
      transferred: upload.transferred,
      total: upload.total,
      initialBytes: upload.transferred,
      running: true
    )
    logger?.info(
      "app registered an SDK resumed upload",
      .identifier(item.hex),
      .count(Int(upload.transferred)),
      .count(Int(upload.total))
    )
  }

  private func resumedFinished(
    item: ItemIdentifier,
    node: MegaNode?,
    cancelled: Bool,
    failure: MegaError?,
    mega: any MegaProtocol
  ) {
    if let info = resumedInfo[item] {
      resumedInfo[item] = ResumedInfo(
        name: info.name,
        transferred: info.transferred,
        total: info.total,
        initialBytes: info.initialBytes,
        running: false
      )
    }
    if let waiter = resumedWaiters.removeValue(forKey: item) {
      if let node, !cancelled {
        waiter.resume(returning: .success(node))
      } else {
        waiter.resume(returning: .failure(failure ?? .cancelled))
      }
      return
    }
    // A finish whose start was missed still leaves the finished node unclaimed.
    guard running[item] == nil, let node, !cancelled else { return }
    let reader = ItemStoreReader(url: storeURL)
    let pending = try? reader.pendingUpload(identifier: item)
    let row = try? reader.item(item)
    let parent = pending?.parent ?? row?.parent
    let kind = pending?.kind ?? node.kind
    let staged = stagingURL.appendingPathComponent(item.hex)
    let stamp = kind == .file ? (try? sourceStamp(staged)) ?? .folder : .folder
    do {
      try ItemStoreWriter(url: storeURL).recordUnclaimed(
        identifier: item,
        templateIdentifier: pending?.templateIdentifier,
        parent: parent,
        node: node,
        oldHandle: row?.handle,
        stampSize: kind == .file ? stamp.size : nil,
        stampModified: kind == .file ? stamp.modified : nil,
        now: clock.now
      )
      if pending?.templateIdentifier != nil {
        scheduleStraySweep(item: item, mega: mega)
      }
      logger?.info(
        "app recorded an SDK resumed upload with no call",
        .identifier(item.hex),
        .identifier(node.handle.hex)
      )
    } catch {
      logger?.error("app failed to record a resumed upload", .error(error))
    }
  }

  func performResumed(
    run id: UUID,
    claim: UUID,
    call: Call
  ) async -> Result<StoredItem?, any Error> {
    await pending.begin()
    let result = await withCheckedContinuation {
      (continuation: CheckedContinuation<Result<MegaNode, MegaError>, Never>) in
      resumedWaiters[call.item] = continuation
    }
    switch result {
    case .success(let node):
      return await finish(run: id, claim: claim, call: call, node: node, error: nil)
    case .failure(let error):
      return await finish(run: id, claim: claim, call: call, node: nil, error: error)
    }
  }

  private func itemIdentifier(from path: URL) -> ItemIdentifier? {
    guard path.deletingLastPathComponent().standardizedFileURL == stagingURL.standardizedFileURL
    else {
      return nil
    }
    return ItemIdentifier(hex: path.lastPathComponent)
  }

  /// The uploads Kumo Dev's debug socket reports, including the bytes a resumed
  /// transfer started from.
  public func uploadStates() -> [UploadState] {
    var states = running.map { item, run in
      UploadState(
        item: item.hex,
        name: run.name,
        transferred: run.lastTransferred,
        total: run.total,
        resumedFrom: run.resumedFrom ?? resumedInfo[item]?.initialBytes,
        running: true
      )
    }
    for (item, info) in resumedInfo where running[item] == nil {
      states.append(
        UploadState(
          item: item.hex,
          name: info.name,
          transferred: info.transferred,
          total: info.total,
          resumedFrom: info.initialBytes,
          running: info.running
        )
      )
    }
    return states.sorted { $0.item < $1.item }
  }
}
