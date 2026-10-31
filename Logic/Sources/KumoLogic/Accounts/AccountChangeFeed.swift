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

  /// Applies each change batch on MEGA's SDK thread (ADR-0004). The applier
  /// holds the batches until the sign-in's full fetch has written the store.
  func observeChanges(_ mega: any MegaProtocol, holding: Bool) {
    let applier = StoreChangeApplier(
      storeURL: storeURL(for: domainIdentifier),
      clock: clock,
      logger: logger,
      holding: holding
    ) { [weak self] in
      Task { [weak self] in
        await self?.storeDidChange()
      }
    }
    changeApplier = applier
    mega.observeNodeChanges { batch in
      applier.receive(batch)
    }
  }

  /// Registers the 1-second signal as Kumo's pending work, so
  /// `waitUntilStable` cannot return before fileproviderd was told.
  func storeDidChange() async {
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
  private static let maximumSignalAttempts = 5

  private func runSignals() async {
    var attempts = 0
    while signalledGeneration < signalGeneration {
      do {
        try await clock.sleep(for: 1)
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
      } else {
        attempts += 1
        logger?.error("working-set signal was not delivered")
        if attempts >= Self.maximumSignalAttempts {
          break
        }
      }
    }
    signalTask = nil
    await pending.end()
  }
}
