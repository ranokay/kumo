/// Wake and network events, catch-up, and the reconciliation a full reload
/// needs (ADR-0004).
extension AccountEngine {
  /// Starts following the Mac's events once this Account is signed in. No
  /// event means no catch-up: sign-in's and resume's `fetchNodes` already
  /// brought the store up to date.
  func startObservingMacEvents() {
    guard macObserver == nil else { return }
    let source = macEvents
    macObserver = Task { [weak self] in
      for await event in source.events() {
        guard let self else { return }
        await self.macDidChange(event)
      }
    }
  }

  private func macDidChange(_ event: MacEvent) {
    guard isSignedIn else { return }
    switch event {
    case .woke, .networkRestored:
      _ = startCatchUp()
      reconcileIfOwed()
    }
  }

  /// Whether this Account's store owes a reconciliation with MEGA's tree.
  nonisolated var reconcileMarker: ReconcileMarker {
    ReconcileMarker(storeURL: storeURL(for: domainIdentifier))
  }

  /// The store now matches MEGA's tree, whatever it missed before.
  private func reloadReconciled(itemCount: Int, changed: Bool) {
    logger?.info("app reconciled a reload", .count(itemCount), .flag(changed))
    reconcileMarker.clear()
    reconciledReloads += 1
  }

  /// Reloads when a failed store write or an abandoned reload left the store
  /// owing a reconciliation. Resume pays the same debt at launch.
  private func reconcileIfOwed() {
    guard reconcileMarker.isSet, changeApplier?.isReloading == false else { return }
    Task { [weak self] in
      try? await self?.forceReload()
    }
  }

  /// Runs one catch-up now through the same per-Account path wake and network
  /// events use. Kumo Dev's debug socket calls it.
  public func forceCatchUp() async throws {
    guard isSignedIn, let task = startCatchUp() else {
      throw MegaError.notSignedIn
    }
    switch await task.value {
    case .completed:
      return
    case .timedOut:
      throw CatchUpError.timedOut
    case .failed(let reason):
      throw CatchUpError.failed(reason)
    }
  }

  /// At most one catch-up runs per Account. The SDK's `catchup` never fails
  /// and stays pending while MEGA is unreachable, so stacking a request for
  /// every event would pile up work that can never complete.
  @discardableResult
  func startCatchUp() -> Task<CatchUpOutcome, Never>? {
    guard isSignedIn else { return nil }
    if let catchUpTask { return catchUpTask }
    let task = Task { [weak self] in
      guard let self else { return CatchUpOutcome.failed("the engine was released") }
      return await self.runCatchUp()
    }
    catchUpTask = task
    return task
  }

  private func runCatchUp() async -> CatchUpOutcome {
    guard let mega else { return .failed(MegaError.notSignedIn.description) }
    await pending.begin()
    let outcome: CatchUpOutcome
    do {
      try await CompletionRace.wait(timeout: Self.catchUpTimeout, clock: clock) {
        try await mega.catchup()
      }
      logger?.info("app caught up with MEGA")
      await uploads.cleanupStaging(mega: mega)
      outcome = .completed
    } catch CompletionRace.Failure.timedOut {
      logger?.warning("app catch-up timed out")
      outcome = .timedOut
    } catch {
      logger?.error("app catch-up failed", .error(error))
      outcome = .failed(String(describing: error))
    }
    await pending.end()
    catchUpTask = nil
    return outcome
  }

  /// Re-reads the Account's whole tree from the servers and writes every
  /// difference to the store as an ordinary change. The SDK's reload reports no
  /// per-node batches, only the `NULL` this waits for, so the engine reads the
  /// tree itself.
  ///
  /// The wait resumes on three paths: the reconciliation that follows the
  /// `NULL`, `reloadTimeout` when the `NULL` never comes, and `shutdown`.
  public func forceReload() async throws {
    guard let mega, record != nil, let applier = changeApplier else {
      throw MegaError.notSignedIn
    }
    let asked = applier.expectReload()
    try await boundedReloadEnd(applier: applier) {
      guard asked else { return }
      do {
        try await mega.reload()
      } catch {
        applier.cancelReload()
        throw error
      }
    }
  }

  /// A reload MEGA started has the same bound as one Kumo asked for, so a
  /// `NULL` that never comes cannot leave every later batch dropped.
  func reloadDidBegin() async {
    guard let applier = changeApplier else { return }
    try? await boundedReloadEnd(applier: applier) {
      // MEGA started this reload, so there is no request to send.
    }
  }

  func reloadDidEnd() async {
    await reconcileReload()
  }

  /// Fails every caller waiting on a reload, for a shutdown during the wait.
  func failReloadWaiters(_ error: any Error) {
    let waiters = reloadWaiters
    reloadWaiters.removeAll()
    for waiter in waiters {
      waiter.resume(throwing: error)
    }
  }

  private func boundedReloadEnd(
    applier: StoreChangeApplier,
    request: @escaping @Sendable () async throws -> Void
  ) async throws {
    let reconciledBefore = reconciledReloads
    do {
      try await CompletionRace.wait(timeout: Self.reloadTimeout, clock: clock) { [weak self] in
        try await request()
        try await self?.waitForReloadEnd()
      }
    } catch CompletionRace.Failure.timedOut {
      if applier.abandonReload() {
        // Batches were dropped while the reload was awaited, and the tree that
        // was to replace them never came.
        reconcileMarker.set()
        logger?.error("app gave up on a reload whose end never came")
        failReloadWaiters(ReloadError.timedOut)
        throw ReloadError.timedOut
      }
      if reloadInProgress || applier.isReloading {
        // The `NULL` arrived in time and the reconciliation is running. It is
        // local work that ends the wait itself.
        try await waitForReloadEnd()
        return
      }
      // Neither waiting nor reconciling: the reload ended as this deadline
      // passed, or another waiter gave up on it first.
      guard reconciledReloads > reconciledBefore else { throw ReloadError.timedOut }
    }
  }

  private func waitForReloadEnd() async throws {
    while reloadInProgress || changeApplier?.isReloading == true {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        reloadWaiters.append(continuation)
      }
    }
  }

  private func reconcileReload() async {
    guard !reloadInProgress else { return }
    reloadInProgress = true
    await pending.begin()
    var failure: (any Error)?
    do {
      guard let mega, record != nil else { throw MegaError.notSignedIn }
      let root = try await mega.rootNode()
      let rubbish = try await mega.rubbishNode()
      let items = try await accountNodes(mega, root: root.handle, rubbish: rubbish.handle)
      let storeURL = storeURL(for: domainIdentifier)
      let unclaimed =
        (try? ItemStoreReader(url: storeURL).unclaimedUploadHandles())
        ?? UnclaimedUploadHandles(finished: [], old: [])
      let claims = uploadClaims
      let hidden = HiddenUploads(
        unclaimed: unclaimed,
        isClaimed: { claims.matches(node: $0, onlyTrackingReload: true) }
      )
      let pendingCloud =
        (try? ItemStoreReader(url: storeURL).pendingCloudHold()) ?? PendingCloudHold.none
      let building =
        (try? ItemStoreReader(url: storeURL).packageCopyHandles()) ?? []
      let changed = try ItemStoreWriter(url: storeURL)
        .reconcile(
          items: items,
          root: root.handle,
          trashRoot: rubbish.handle,
          staging: (try? ItemStoreReader(url: storeURL).stagingHandle()) ?? nil,
          pendingCloud: pendingCloud,
          building: building,
          now: clock.now,
          hidden: hidden
        )
      reloadReconciled(itemCount: items.count, changed: changed != nil)
      if changed != nil {
        await storeDidChange()
      }
    } catch {
      failure = error
      logger?.error("app failed to reconcile a reload", .error(error))
    }
    changeApplier?.resumeAfterReload()
    reloadInProgress = false
    await pending.end()
    let waiters = reloadWaiters
    reloadWaiters.removeAll()
    for waiter in waiters {
      if let failure {
        waiter.resume(throwing: failure)
      } else {
        waiter.resume()
      }
    }
  }
}
