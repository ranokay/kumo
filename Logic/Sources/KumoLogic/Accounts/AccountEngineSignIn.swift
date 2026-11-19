import Foundation

extension AccountEngine {
  /// Every node of the Account's own trees: the Cloud Drive and the Rubbish
  /// Bin, which Finder shows as the Trash (ADR-0005). Neither root is a row.
  func accountNodes(
    _ mega: any MegaProtocol,
    root: MegaHandle,
    rubbish: MegaHandle
  ) async throws -> [MegaNode] {
    var nodes: [MegaNode] = []
    var folders: [MegaHandle] = [root, rubbish]
    var seen: Set<MegaHandle> = [root, rubbish]

    while let folder = folders.popLast() {
      for child in try await mega.children(of: folder) {
        guard seen.insert(child.handle).inserted else { continue }
        nodes.append(child)
        if child.kind == .folder {
          folders.append(child.handle)
        }
      }
    }
    return nodes
  }

  func discardStore(for domainIdentifier: String) {
    let url = storeURL(for: domainIdentifier)
    for suffix in ["", "-wal", "-shm"] {
      try? FileManager.default.removeItem(
        at: URL(fileURLWithPath: url.path + suffix)
      )
    }
    ReconcileMarker(storeURL: url).clear()
  }
}

extension AccountEngine {
  /// Resumes an Account without its password. It migrates an older store,
  /// fetches the nodes and registers the change feed before the fetch, so the
  /// action packets MEGA replayed while Kumo was quit reach the store (ADR-0004).
  public func resume(
    _ record: AccountRecord,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void = { _ in
      // The caller does not need progress.
    }
  ) async throws {
    guard record.domainIdentifier == domainIdentifier else {
      throw Failure.domainMismatch(
        expected: domainIdentifier, found: record.domainIdentifier)
    }
    guard let token = try sessions.token(for: record.userHandle) else {
      throw Failure.sessionMissing(record.userHandle)
    }
    // Each attempt holds thumbnail requests until it finishes, and every failure
    // path releases them, so a request ends with a retryable error instead of
    // parking for the life of the app. The release on success is redundant:
    // `startPanelAccount` lets them through as soon as it can fetch.
    thumbnailBlocks.insert(.appStarting)
    defer { releaseThumbnails(from: .appStarting) }
    let storeFileURL = storeURL(for: record.domainIdentifier)
    // A lost store is rebuilt after the fetch below; one that is present is
    // migrated before the extension can read it.
    if FileManager.default.fileExists(atPath: storeFileURL.path) {
      try migrateStore(at: storeFileURL)
    }
    // A crash mid-upload can lose the node-feed changes its claims were
    // holding. The reload path reads the whole tree and writes every difference,
    // so those changes return (ADR-0012). A store written before the Trash was
    // synced has no Rubbish Bin handle and reconciles for the same reason, so
    // items already in the bin appear in Finder's Trash. So does a store whose
    // last run left it owing a reconciliation: a change batch it could not
    // write, or a reload that never ended.
    let reader = ItemStoreReader(url: storeFileURL)
    let hadPendingUploads = ((try? reader.pendingUploadCount()) ?? 0) > 0
    let needsTrashMigration = (try? reader.rubbishHandle()) == nil
    let owesReconcile = reconcileMarker.isSet
    // A store file that is gone is a store the Account has lost, and the rebuild
    // below writes a new one with new identifiers and a new epoch (ADR-0003,
    // CONF-12).
    let storeMissing = !FileManager.default.fileExists(atPath: storeFileURL.path)
    let mega = self.mega ?? megaFactory.makeMega(for: domainIdentifier)
    self.mega = mega
    // No read-ahead or streamed clone outlives the process, so a resume
    // starts with none (ADR-0018).
    await streaming.deleteAllCaches()
    await uploads.setAccountEmail(record.email)
    await downloads.setAccountEmail(record.email)
    await streaming.setAccountEmail(record.email)
    await uploads.setMega(mega)
    // Hold every pending upload's node change before the feed starts, and
    // follow the SDK's resumed transfers before `fetchNodes` reports them.
    try? await uploads.primePendingClaims()
    await uploads.observeResumedUploads(mega)
    let session = MegaSession(
      token: token,
      account: MegaAccount(userHandle: record.userHandle, email: record.email)
    )
    await pending.begin()
    do {
      let handle = try await mega.resume(session)
      observeChanges(mega, holding: false)
      try await mega.fetchNodes(progress: progress)
      let panelAccount = await loadPanelAccount(mega, email: record.email)

      let root = try await mega.rootNode()
      let reader = ItemStoreReader(url: storeFileURL)
      guard handle == record.userHandle else {
        throw Failure.userMismatch(expected: record.userHandle, found: handle)
      }
      if storeMissing {
        // The Account lost its store while it was quit, so the rebuild writes a
        // new one from the tree just fetched and asks the system to re-import
        // the items on disk (ADR-0003, CONF-12). A failed re-import leaves the
        // marker up and the retries armed; the Drive answers retryably rather
        // than losing what is on disk.
        try await rebuildLostStore(mega: mega)
      } else {
        guard let storedRoot = try reader.rootHandle() else {
          throw ItemStoreError.notInitialized(reader.url.path)
        }
        guard storedRoot == root.handle else {
          throw Failure.rootMismatch(expected: storedRoot, found: root.handle)
        }
        // A run that wrote the rebuilt store and died before the system took the
        // re-import leaves its marker: finish it here, or the Drive would answer
        // retryably for good (ADR-0003, CONF-12).
        await finishPendingRebuild()
      }

      try await ensureDomain(record)
      self.record = record
      startPanelAccount(panelAccount, mega: mega)
      startObservingMacEvents()
      #if KUMO_DEBUG
        await uploads.setStopPoints(stopPoints)
      #endif
      try await finishResume(
        record: record,
        mega: mega,
        root: root,
        debts: ResumeDebts(
          hadPendingUploads: hadPendingUploads,
          needsTrashMigration: needsTrashMigration,
          owesReconcile: owesReconcile
        )
      )
      await pending.end()
    } catch {
      await pending.end()
      throw error
    }
  }

  /// What a resume owes the store before it can serve Finder.
  struct ResumeDebts: Sendable {
    let hadPendingUploads: Bool
    let needsTrashMigration: Bool
    let owesReconcile: Bool
  }

  /// The store work a resume does after the tree is fetched and the store is
  /// checked: the staging folder, the sweeps, the reconciliation one of the
  /// debts asks for, and the error reset (ADR-0012, ADR-0004).
  private func finishResume(
    record: AccountRecord,
    mega: any MegaProtocol,
    root: MegaNode,
    debts: ResumeDebts
  ) async throws {
    _ = try? await staging.ensure(mega: mega, root: root.handle)
    await downloads.sweepStaleFiles()
    await uploads.sweepStaleFiles()
    if debts.hadPendingUploads || debts.needsTrashMigration || debts.owesReconcile {
      do {
        try await forceReload()
        if debts.hadPendingUploads {
          // A new Version's marker has served its purpose; the next modifyItem
          // writes its own. A creation's marker still holds its template, and a
          // resumed transfer keeps its own edit marker.
          try? await uploads.clearRecoveredEditMarkers()
        }
        logger?.info("app reconciled the store on resume")
      } catch {
        logger?.error(
          "app failed to reconcile the store on resume",
          .error(error)
        )
      }
    }
    await uploads.finishResume()
    await uploads.sweepStrays(mega: mega)
    await uploads.cleanupStaging(mega: mega)
    await uploads.resumePendingCloudVersions()
    await fileProvider.signalErrorResolved(
      driveIdentifier: record.domainIdentifier,
      error: .serverUnreachable
    )
  }
}
