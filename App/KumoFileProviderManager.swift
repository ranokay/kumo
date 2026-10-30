@preconcurrency import FileProvider
import Foundation
import KumoLogic
import os

enum KumoFileProviderManagerError: Error, CustomStringConvertible {
  case domainMissing(String)
  case stabilizationTimedOut(String)

  var description: String {
    switch self {
    case .domainMissing(let identifier):
      return "Kumo Dev has no Drive with identifier \(identifier)"
    case .stabilizationTimedOut(let identifier):
      return "waitForStabilization did not answer for \(identifier) before its timeout"
    }
  }
}

/// The File Provider manager as the Account engine sees it.
nonisolated final class KumoFileProviderManager: FileProviderManaging, @unchecked Sendable {
  private let logger = Logger(subsystem: Variant.logSubsystem(), category: "fileprovider")

  func addDomain(identifier: String, displayName: String) async throws {
    let domain = NSFileProviderDomain(
      identifier: NSFileProviderDomainIdentifier(identifier),
      displayName: displayName
    )
    let logger = self.logger
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      NSFileProviderManager.add(domain) { error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          logger.info(
            "domain added id=\(identifier, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
          )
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
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        try await withCheckedThrowingContinuation {
          (continuation: CheckedContinuation<Void, any Error>) in
          box.manager.waitForStabilization { error in
            if let error {
              continuation.resume(throwing: error)
            } else {
              continuation.resume()
            }
          }
        }
      }
      group.addTask {
        try await Task.sleep(for: .seconds(max(timeout, 0)))
        throw KumoFileProviderManagerError.stabilizationTimedOut(identifier)
      }
      defer { group.cancelAll() }
      _ = try await group.next()
    }
    logger.info(
      "drive stabilized id=\(identifier, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
    )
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
