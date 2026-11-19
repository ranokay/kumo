extension AccountEngine {
  /// Holds the working-set signal until `releaseWorkingSetSignal`. Kumo Dev's
  /// debug socket uses it as a named stop point so a live test can put several
  /// changes in the store before fileproviderd enumerates them.
  public func holdWorkingSetSignal() {
    signalHeld = true
  }

  public func releaseWorkingSetSignal() {
    signalHeld = false
    let waiters = signalWaiters
    signalWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  /// Applies each node event on MEGA's SDK thread (ADR-0004). The applier
  /// holds the batches until the sign-in's full fetch has written the store,
  /// drops the batches a reload supersedes, and tells the engine when a
  /// reload's `NULL` arrives so it can reconcile the store.
  func observeChanges(_ mega: any MegaProtocol, holding: Bool) {
    let applier = StoreChangeApplier(
      storeURL: storeURL(for: domainIdentifier),
      clock: clock,
      logger: logger,
      holding: holding,
      claims: uploadClaims,
      onWrite: { [weak self] in
        Task { [weak self] in
          await self?.storeDidChange()
        }
      },
      onReloadBegan: { [weak self] in
        Task { [weak self] in
          await self?.reloadDidBegin()
        }
      },
      onReload: { [weak self] in
        Task { [weak self] in
          await self?.reloadDidEnd()
        }
      }
    )
    changeApplier = applier
    mega.observeNodeEvents { event in
      applier.receive(event)
    }
  }

  /// Registers the 1-second signal as Kumo's pending work, so
  /// `waitUntilStable` cannot return before fileproviderd was told.
  func storeDidChange() async {
    // A new Version drops that version's read-aheads and cache (ADR-0018).
    await pruneStreamVersions()
    signalGeneration += 1
    guard signalTask == nil, !signalStarting else { return }
    signalStarting = true
    await pending.begin()
    signalStarting = false
    signalTask = Task { [weak self] in
      await self?.runSignals()
    }
  }

  /// One task per Drive: it sleeps 1 second, signals once, and repeats only if
  /// a change arrived while the signal was in flight. That keeps at most one
  /// signal per Drive and coalesces a burst (ADR-0004).
  ///
  /// A failed signal leaves its generation pending. After five fast attempts it
  /// keeps trying every minute, so File Provider recovering without another
  /// store write still reaches Finder.
  private static let maximumSignalAttempts = 5
  private static let signalDelay = 1.0
  private static let recoveryDelay = 60.0

  private func runSignals() async {
    var attempts = 0
    var delay = Self.signalDelay
    while signalledGeneration < signalGeneration {
      do {
        try await clock.sleep(for: delay)
      } catch {
        break
      }
      while signalHeld {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          signalWaiters.append(continuation)
        }
      }
      let generation = signalGeneration
      if await fileProvider.signalWorkingSet(driveIdentifier: domainIdentifier) {
        signalledGeneration = generation
        attempts = 0
        delay = Self.signalDelay
      } else {
        attempts += 1
        logger?.error("working-set signal was not delivered")
        if attempts >= Self.maximumSignalAttempts {
          delay = Self.recoveryDelay
        }
      }
    }
    signalTask = nil
    await pending.end()
  }
}
