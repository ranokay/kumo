@preconcurrency import FileProvider
import Foundation
import KumoLogic

enum KumoFileProviderManagerError: Error, CustomStringConvertible {
  case domainMissing(String)
  case stabilizationTimedOut(String)

  var description: String {
    switch self {
    case .domainMissing(let identifier):
      return "Kumo Dev has no Drive with identifier \(identifier)"
    case .stabilizationTimedOut(let identifier):
      return AccountEngine.StabilityError.systemWaitTimeoutMessage(identifier: identifier)
    }
  }
}

/// The File Provider manager as the Account engine sees it.
nonisolated final class KumoFileProviderManager: FileProviderManaging, @unchecked Sendable {
  private let logger: KumoLogger

  init(logger: KumoLogger) {
    self.logger = logger
  }

  func addDomain(identifier: String, displayName: String) async throws {
    let domain = NSFileProviderDomain(
      identifier: NSFileProviderDomainIdentifier(identifier),
      displayName: displayName
    )
    // MEGA's Rubbish Bin is the Drive's Trash (ADR-0005). The property defaults
    // to true from macOS 13; setting it keeps the contract explicit.
    domain.supportsSyncingTrash = true
    let logger = self.logger
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      NSFileProviderManager.add(domain) { error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          logger.info("domain added", .identifier(identifier))
          continuation.resume()
        }
      }
    }
  }

  func domainIdentifiers() async throws -> [String] {
    try await NSFileProviderManager.domains().map(\.identifier.rawValue)
  }

  func domainStates() async throws -> [FileProviderDomainState] {
    let domains = try await NSFileProviderManager.domains()
    var states: [FileProviderDomainState] = []
    states.reserveCapacity(domains.count)
    for domain in domains {
      states.append(
        FileProviderDomainState(
          identifier: domain.identifier.rawValue,
          displayName: domain.displayName,
          userEnabled: domain.userEnabled,
          finderPath: await Self.userVisiblePath(for: domain)
        )
      )
    }
    return states
  }

  func waitForStabilization(identifier: String, timeout: TimeInterval) async throws {
    let domains = try await NSFileProviderManager.domains()
    guard let domain = domains.first(where: { $0.identifier.rawValue == identifier }),
      let manager = NSFileProviderManager(for: domain)
    else {
      throw KumoFileProviderManagerError.domainMissing(identifier)
    }
    let box = ManagerBox(manager)
    do {
      try await CompletionRace.wait(timeout: timeout) { completion in
        box.manager.waitForStabilization(completionHandler: completion)
      }
    } catch CompletionRace.Failure.timedOut {
      throw KumoFileProviderManagerError.stabilizationTimedOut(identifier)
    }
    logger.info("drive stabilized", .identifier(identifier))
  }

  /// The item's name in the Drive's user-visible folder. A completion that
  /// returns another name is applied to the disk by fileproviderd first, so a
  /// name that differs from the requested one is the rename landing.
  func localName(driveIdentifier: String, itemIdentifier: String) async -> String? {
    guard let manager = await manager(for: driveIdentifier) else { return nil }
    let box = ManagerBox(manager)
    return await withCheckedContinuation { continuation in
      box.manager.getUserVisibleURL(
        for: NSFileProviderItemIdentifier(itemIdentifier)
      ) { url, _ in
        continuation.resume(returning: url?.lastPathComponent)
      }
    }
  }

  /// Asks the system to download the item, which makes it call `fetchContents`.
  func requestDownloadForItem(driveIdentifier: String, itemIdentifier: String) async {
    guard let manager = await manager(for: driveIdentifier) else { return }
    let box = ManagerBox(manager)
    let logger = self.logger
    await withCheckedContinuation { continuation in
      box.manager.requestDownloadForItem(
        withIdentifier: NSFileProviderItemIdentifier(itemIdentifier)
      ) { error in
        if let error {
          logger.error(
            "download request failed",
            .identifier(itemIdentifier),
            .error(error)
          )
        } else {
          logger.info("download requested", .identifier(itemIdentifier))
        }
        continuation.resume()
      }
    }
  }

  /// Asks the system for one range of a partly streamed file, so the bytes a
  /// read-ahead fetched beyond its reader's last range land on disk
  /// (ADR-0018). A whole-file request would download the file again.
  func requestDownloadForItem(
    driveIdentifier: String,
    itemIdentifier: String,
    offset: Int64,
    length: Int64
  ) async {
    guard let manager = await manager(for: driveIdentifier) else { return }
    let box = ManagerBox(manager)
    let logger = self.logger
    await withCheckedContinuation { continuation in
      box.manager.requestDownloadForItem(
        withIdentifier: NSFileProviderItemIdentifier(itemIdentifier),
        requestedRange: NSRange(location: Int(offset), length: Int(length))
      ) { error in
        if let error {
          logger.error(
            "streamed download request failed",
            .identifier(itemIdentifier),
            .count(Int(offset)),
            .count(Int(length)),
            .error(error)
          )
        } else {
          logger.info(
            "streamed download requested",
            .identifier(itemIdentifier),
            .count(Int(offset)),
            .count(Int(length))
          )
        }
        continuation.resume()
      }
    }
  }

  /// Clears `error` on the Drive's items, so the system retries them.
  func signalErrorResolved(
    driveIdentifier: String,
    error: FileProviderResolvedError
  ) async {
    guard let manager = await manager(for: driveIdentifier) else { return }
    let box = ManagerBox(manager)
    let logger = self.logger
    let resolved: NSError
    switch error {
    case .serverUnreachable:
      resolved = NSError(
        domain: NSFileProviderErrorDomain,
        code: NSFileProviderError.serverUnreachable.rawValue
      )
    case .cannotSynchronize:
      resolved = NSError(
        domain: NSFileProviderErrorDomain,
        code: NSFileProviderError.cannotSynchronize.rawValue
      )
    case .notAuthenticated:
      resolved = NSError(
        domain: NSFileProviderErrorDomain,
        code: NSFileProviderError.notAuthenticated.rawValue
      )
    case .insufficientQuota:
      resolved = NSError(
        domain: NSFileProviderErrorDomain,
        code: NSFileProviderError.insufficientQuota.rawValue
      )
    }
    await withCheckedContinuation { continuation in
      box.manager.signalErrorResolved(resolved) { failure in
        if let failure {
          logger.error(
            "error-resolved signal failed",
            .identifier(driveIdentifier),
            .error(failure)
          )
        } else {
          logger.info("signalled error resolved", .identifier(driveIdentifier))
        }
        continuation.resume()
      }
    }
  }

  /// Asks fileproviderd to re-import every item on disk below the Drive root.
  /// Its completion means the re-import began, not that it ended: the system then
  /// calls `createItem` with `.mayAlreadyExist` for each item (ADR-0003,
  /// CONF-12).
  func reimportItems(driveIdentifier: String) async throws {
    guard let manager = await manager(for: driveIdentifier) else {
      throw KumoFileProviderManagerError.domainMissing(driveIdentifier)
    }
    let box = ManagerBox(manager)
    let logger = self.logger
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      box.manager.reimportItems(below: .rootContainer) { error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          logger.info("asked the system to re-import the Drive", .identifier(driveIdentifier))
          continuation.resume()
        }
      }
    }
  }

  /// Asks fileproviderd to enumerate the Drive's working set, which is how a
  /// store change reaches Finder (ADR-0004).
  func signalWorkingSet(driveIdentifier: String) async -> Bool {
    guard let manager = await manager(for: driveIdentifier) else { return false }
    let box = ManagerBox(manager)
    let logger = self.logger
    return await withCheckedContinuation {
      (continuation: CheckedContinuation<Bool, Never>) in
      box.manager.signalEnumerator(for: .workingSet) { error in
        if let error {
          logger.error(
            "working-set signal failed",
            .identifier(driveIdentifier),
            .error(error)
          )
        } else {
          logger.info("signalled the working set", .identifier(driveIdentifier))
        }
        continuation.resume(returning: error == nil)
      }
    }
  }

  /// Turns a downloaded item back into a Placeholder (Finder's Remove Download).
  func evictItem(driveIdentifier: String, itemIdentifier: String) async throws {
    guard let manager = await manager(for: driveIdentifier) else {
      throw KumoFileProviderManagerError.domainMissing(driveIdentifier)
    }
    let box = ManagerBox(manager)
    let logger = self.logger
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      box.manager.evictItem(identifier: NSFileProviderItemIdentifier(itemIdentifier)) { error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          logger.info("download evicted", .identifier(itemIdentifier))
          continuation.resume()
        }
      }
    }
  }

  /// The Drive's root folder as Finder shows it, from
  /// `NSFileProviderManager`'s user-visible URL.
  func userVisibleRootURL(identifier: String) async -> URL? {
    guard let manager = await manager(for: identifier) else { return nil }
    let box = ManagerBox(manager)
    return await withCheckedContinuation { continuation in
      box.manager.getUserVisibleURL(for: .rootContainer) { url, _ in
        continuation.resume(returning: url)
      }
    }
  }

  /// The Drive's Trash as Finder shows it, so a debug scenario can drive Put
  /// Back and Delete Immediately in the same folder the user sees. Only Kumo
  /// Dev's debug socket asks, so a release build compiles it out.
  #if KUMO_DEBUG
    func trashURL(identifier: String) async -> URL? {
      guard let manager = await manager(for: identifier) else { return nil }
      let box = ManagerBox(manager)
      return await withCheckedContinuation { continuation in
        box.manager.getUserVisibleURL(for: .trashContainer) { url, _ in
          continuation.resume(returning: url)
        }
      }
    }
  #endif

  private func manager(for identifier: String) async -> NSFileProviderManager? {
    guard
      let domain = try? await NSFileProviderManager.domains().first(where: {
        $0.identifier.rawValue == identifier
      })
    else {
      logger.error("no Drive for the File Provider call", .identifier(identifier))
      return nil
    }
    return NSFileProviderManager(for: domain)
  }

  private static func userVisiblePath(for domain: NSFileProviderDomain) async -> String? {
    guard let manager = NSFileProviderManager(for: domain) else { return nil }
    let box = ManagerBox(manager)
    return await withCheckedContinuation { continuation in
      box.manager.getUserVisibleURL(for: .rootContainer) { url, _ in
        continuation.resume(returning: url?.path)
      }
    }
  }
}

nonisolated private final class ManagerBox: @unchecked Sendable {
  let manager: NSFileProviderManager

  init(_ manager: NSFileProviderManager) {
    self.manager = manager
  }
}
