import Foundation

/// The uploads the SDK carries on with after a restart. They have no call, so
/// each becomes a run with no sinks: a retry attaches to it, a newer save
/// cancels it, `deleteItem` waits for it, and a finish with no waiter leaves an
/// unclaimed marker (ADR-0012).
extension AccountUploads {
  func observeResumedUploads(_ mega: any MegaProtocol) {
    let identifier = ObjectIdentifier(mega as AnyObject)
    if resumedObserver != nil, observedMega == identifier { return }
    resumedObserver?.cancel()
    observedMega = identifier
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
    observedMega = nil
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
      let row = try? reader.item(pending.identifier)
      let claim = claims.begin(
        UploadClaims.Claim(
          item: pending.identifier,
          generation: UUID(),
          oldHandle: row?.handle,
          parent: parentHandle,
          name: pending.name,
          kind: pending.kind,
          size: pending.kind == .file ? pending.stamp?.size : nil,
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

  /// Waits until `.started` registers the SDK transfer at the item's path, so a
  /// call that reaches the app first joins it instead of starting a duplicate.
  func waitForResumedStart(_ item: ItemIdentifier) async {
    await withCheckedContinuation { continuation in
      resumedStartWaiters[item, default: []].append(continuation)
      let clock = self.clock
      Task { [weak self] in
        try? await clock.sleep(for: 5)
        await self?.expireResumedStart(item)
      }
    }
  }

  private func expireResumedStart(_ item: ItemIdentifier) {
    resumeResumedStartWaiters(item)
  }

  private func resumeResumedStartWaiters(_ item: ItemIdentifier) {
    for waiter in resumedStartWaiters.removeValue(forKey: item) ?? [] {
      waiter.resume()
    }
  }

  private func handleResumed(
    _ event: MegaUploadResumption,
    mega: any MegaProtocol
  ) async {
    switch event {
    case .started(let upload):
      await resumedStarted(upload, mega: mega)
    case .progress(let path, let transferred, let total):
      guard let item = itemIdentifier(from: path) else { return }
      noteProgress(
        item: item,
        run: running[item]?.id ?? UUID(),
        value: MegaTransferProgress(transferred: transferred, total: total)
      )
    case .finished(let path, let node, let cancelled, let failure):
      guard let item = itemIdentifier(from: path) else { return }
      await resumedFinished(
        item: item, node: node, cancelled: cancelled, failure: failure, mega: mega)
    }
  }

  // A resumed start builds the run and its claim without suspending.
  // swiftlint:disable:next function_body_length
  private func resumedStarted(_ upload: MegaActiveUpload, mega: any MegaProtocol) async {
    guard let item = itemIdentifier(from: upload.path) else { return }
    // A call that reached the app first already has a run; this event is only
    // byte evidence for it.
    if running[item] != nil {
      resumedInfo[item] = ResumedInfo(
        name: upload.name,
        transferred: upload.transferred,
        total: upload.total,
        initialBytes: upload.transferred,
        running: true
      )
      resumeResumedStartWaiters(item)
      return
    }
    let reader = ItemStoreReader(url: storeURL)
    let pendingRow = try? reader.pendingUpload(identifier: item)
    let row = try? reader.item(item)
    let name = pendingRow?.name ?? upload.name
    let kind = pendingRow?.kind ?? .file
    // The stamp is the content the transfer started from, written when that
    // call began. A newer save has already replaced the clone by now, and an
    // older store has no stamp at all; neither may match it.
    let stamp = kind == .file ? (pendingRow?.stamp ?? .unknown) : .folder
    let destination: ItemDestination
    if row?.inTrash == true {
      destination = .trash
    } else if let parent = pendingRow?.parent ?? row?.parent {
      destination = .parent(parent)
    } else {
      destination = .parent((try? reader.item(handle: upload.parent))?.identifier)
    }
    let oldHandle = row?.handle
    let claim = claims.begin(
      UploadClaims.Claim(
        item: item,
        generation: UUID(),
        oldHandle: oldHandle,
        parent: upload.parent,
        name: name,
        kind: kind,
        size: kind == .file ? pendingRow?.stamp?.size : nil
      ))
    if kind == .file {
      sleepPrevention.uploadStarted()
    }
    // A resumed edit uploads to the staging folder, so it continues the staged
    // edit the SDK's transfer was making; a creation continues its own marker.
    let stagedEdit =
      kind == .file && pendingRow?.templateIdentifier == nil
      ? try? ItemStoreReader(url: storeURL).stagedEdit(name: upload.name) : nil
    let call = Call(
      item: item,
      template: pendingRow?.templateIdentifier,
      targetDestination: destination,
      parentHandle: upload.parent,
      targetName: name,
      baseName: row?.name ?? name,
      baseDestination: row.map(AccountEdits.currentDestination) ?? destination,
      kind: kind,
      stagedPath: kind == .file ? upload.path : nil,
      stamp: stamp,
      oldHandle: oldHandle,
      rowHandle: oldHandle,
      mega: mega,
      stagedEdit: stagedEdit,
      baseHandle: oldHandle,
      reimport: false,
      requestName: name,
      requestDestination: row.map(AccountEdits.currentDestination) ?? destination,
      renames: false,
      moves: false
    )
    await pending.begin()
    // A call can take the item's slot while `pending` suspends. Keep its run
    // instead of replacing it with this SDK transfer.
    if running[item] != nil {
      resumeResumedStartWaiters(item)
      await pending.end()
      if kind == .file {
        sleepPrevention.uploadFinished()
      }
      return
    }
    let id = UUID()
    let (finishSignal, finishContinuation) = AsyncStream.makeStream(of: Void.self)
    let task = Task {
      for await _ in finishSignal {
        // The SDK's finish event ends this task; the signal carries no value.
      }
      return Result<StoredItem?, any Error>.failure(UploadFailure.superseded)
    }
    resumedRuns[upload.path.path] = ResumedRun(
      id: id, claim: claim, call: call, signal: finishContinuation)
    running[item] = Run(
      id: id,
      name: name,
      displayName: name,
      stamp: stamp,
      isResumed: true,
      task: task,
      token: nil,
      path: upload.path,
      mega: mega,
      lastProgress: clock.now,
      lastTransferred: upload.transferred,
      total: upload.total,
      resumedFrom: upload.transferred
    )
    resumeResumedStartWaiters(item)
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
  ) async {
    if let info = resumedInfo[item] {
      resumedInfo[item] = ResumedInfo(
        name: info.name,
        transferred: info.transferred,
        total: info.total,
        initialBytes: info.initialBytes,
        running: false
      )
    }
    resumeResumedStartWaiters(item)
    let path = stagingURL.appendingPathComponent(item.hex)
    if let run = resumedRuns.removeValue(forKey: path.path) {
      let error: (any Error)? = cancelled ? (failure ?? MegaError.cancelled) : failure
      _ = await finish(
        run: run.id,
        claim: run.claim,
        call: run.call,
        node: cancelled ? nil : node,
        error: error
      )
      run.signal.finish()
      return
    }
    // A finish whose start was missed still leaves the finished node unclaimed.
    guard running[item] == nil, let node, !cancelled else { return }
    let reader = ItemStoreReader(url: storeURL)
    let pendingRow = try? reader.pendingUpload(identifier: item)
    let row = try? reader.item(item)
    let parent = pendingRow?.parent ?? row?.parent
    let kind = pendingRow?.kind ?? node.kind
    let stamp = kind == .file ? (pendingRow?.stamp ?? .unknown) : .folder
    if kind == .file, pendingRow?.templateIdentifier == nil,
      (try? reader.stagedEdit(name: node.name)) != nil
    {
      // A resumed edit's transfer: the record now names its staged node, and a
      // retry claims it (UPLOAD-19).
      try? ItemStoreWriter(url: storeURL).setStagedHandle(
        name: node.name, handle: node.handle)
      logger?.info(
        "app recorded a resumed staged upload",
        .identifier(item.hex),
        .identifier(node.handle.hex)
      )
      return
    }
    do {
      try ItemStoreWriter(url: storeURL).recordUnclaimed(
        identifier: item,
        templateIdentifier: pendingRow?.templateIdentifier,
        parent: parent,
        node: node,
        oldHandle: row?.handle,
        stamp: kind == .file ? stamp : nil,
        inTrash: row?.inTrash ?? false,
        now: clock.now
      )
      if pendingRow?.templateIdentifier != nil {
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
