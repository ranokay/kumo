import Foundation

extension AccountEngine {
  /// Finishes Kumo's own work, including a due working-set signal, and then
  /// waits for fileproviderd to catch up with the Drive. A turned-off Drive
  /// never answers `waitForStabilization` (ADR-0015), so it fails before the
  /// call.
  public func waitUntilStable(timeout: TimeInterval) async throws -> StabilityReport {
    let start = Date()
    let deadline = start.addingTimeInterval(max(timeout, 0))

    let states = try await fileProvider.domainStates()
    if let off = states.first(where: {
      $0.identifier == domainIdentifier && !$0.userEnabled
    }) {
      throw StabilityError.driveTurnedOff(
        displayName: off.displayName,
        finderPath: off.finderPath
      )
    }

    do {
      try await pending.waitUntilIdle(timeout: max(deadline.timeIntervalSinceNow, 0))
    } catch {
      throw StabilityError.timedOut
    }

    let systemTimeout = deadline.timeIntervalSinceNow
    guard systemTimeout > 0 else { throw StabilityError.timedOut }
    do {
      try await fileProvider.waitForStabilization(
        identifier: domainIdentifier,
        timeout: systemTimeout
      )
    } catch {
      throw StabilityError.systemWaitFailed(String(describing: error))
    }
    return StabilityReport(elapsed: Date().timeIntervalSince(start))
  }

}
