import Foundation
import KumoLogic

/// Builds one `MegaSDKAdapter` per Account. Its cache folder is
/// `<app group>/MegaSDK/<domain id>/`, the same random identifier as the item
/// store.
nonisolated struct MegaSDKFactory: MegaFactory {
  let directory: URL

  func makeMega(for domainIdentifier: String) -> any MegaProtocol {
    let cacheDirectory = directory.appendingPathComponent(domainIdentifier, isDirectory: true)
    try? FileManager.default.createDirectory(
      at: cacheDirectory,
      withIntermediateDirectories: true
    )
    // A non-personal label for the SDK's log lines. The domain identifier is
    // random, and the Account's email never reaches the SDK's logger.
    let label = "account-" + domainIdentifier.prefix(8)
    return MegaSDKAdapter(cacheDirectory: cacheDirectory, accountLabel: label)
  }

  func discardMega(for domainIdentifier: String) {
    try? FileManager.default.removeItem(
      at: directory.appendingPathComponent(domainIdentifier, isDirectory: true)
    )
  }
}
