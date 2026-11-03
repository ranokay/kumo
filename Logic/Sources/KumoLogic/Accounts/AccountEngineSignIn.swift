import Foundation

extension AccountEngine {
  func cloudDriveNodes(
    _ mega: any MegaProtocol,
    root: MegaHandle
  ) async throws -> [MegaNode] {
    var nodes: [MegaNode] = []
    var folders: [MegaHandle] = [root]
    var seen: Set<MegaHandle> = [root]

    while let folder = folders.popLast() {
      for child in try await mega.children(of: folder) {
        guard child.handle != root, seen.insert(child.handle).inserted else { continue }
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
  }
}

extension AccountEngine {
  /// Resumes an Account without its password. It migrates an older store,
  /// fetches the nodes and registers the change feed before the fetch, so the
  /// action packets MEGA replayed while Kumo was quit reach the store (ADR-0004).
  public func resume(  // swiftlint:disable:this function_body_length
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
    // Each attempt holds thumbnail requests until it finishes, so a retry after
    // a failed resume cannot be answered by the half-initialized engine.
    thumbnailBlocks.insert(.appStarting)
    let storeFileURL = storeURL(for: record.domainIdentifier)
    try migrateStore(at: storeFileURL)
    // A crash mid-upload can lose the node-feed changes its claims were
    // holding. The reload path reads the whole tree and writes every difference,
    // so those changes return (ADR-0012).
    let hadPendingUploads =
      ((try? ItemStoreReader(url: storeFileURL).pendingUploadCount()) ?? 0) > 0
    let mega = self.mega ?? megaFactory.makeMega(for: domainIdentifier)
    self.mega = mega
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
      guard let storedRoot = try reader.rootHandle() else {
        throw ItemStoreError.notInitialized(reader.url.path)
      }
      guard handle == record.userHandle else {
        throw Failure.userMismatch(expected: record.userHandle, found: handle)
      }
      guard storedRoot == root.handle else {
        throw Failure.rootMismatch(expected: storedRoot, found: root.handle)
      }

      try await ensureDomain(record)
      self.record = record
      startPanelAccount(panelAccount, mega: mega)
      startObservingMacEvents()
      await downloads.sweepStaleFiles()
      await uploads.sweepStaleFiles()
      if hadPendingUploads {
        do {
          try await forceReload()
          // A new Version's marker has served its purpose; the next modifyItem
          // writes its own. A creation's marker still holds its template.
          try? ItemStoreWriter(url: storeFileURL).clearEditMarkers()
          logger?.info("app reconciled changes a pending upload held")
        } catch {
          logger?.error(
            "app failed to reconcile after a pending upload",
            .error(error)
          )
        }
      }
      await fileProvider.signalErrorResolved(
        driveIdentifier: record.domainIdentifier,
        error: .serverUnreachable
      )
      await pending.end()
    } catch {
      // A failed resume must not leave thumbnail requests parked for the life
      // of the app: they end now and fail as not signed in, which the extension
      // answers as a retryable error.
      releaseThumbnails(from: .appStarting)
      await pending.end()
      throw error
    }
  }
}
