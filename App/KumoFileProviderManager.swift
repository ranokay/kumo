@preconcurrency import FileProvider
import Foundation
import KumoLogic
import os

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
            "domain added id=\(identifier, privacy: .public) displayName=\(displayName, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
          )
          continuation.resume()
        }
      }
    }
  }

  func domainIdentifiers() async throws -> [String] {
    try await NSFileProviderManager.domains().map(\.identifier.rawValue)
  }
}
