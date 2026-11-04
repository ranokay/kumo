import Foundation
import KumoLogic

/// Builds one `MegaSDKAdapter` per Account. Its cache folder is
/// `<app group>/MegaSDK/<domain id>/`, the same random identifier as the item
/// store, and its graphics processor renders only that Account's staged
/// uploads, in `<app group>/Uploads/<domain id>/`.
nonisolated struct MegaSDKFactory: MegaFactory {
  let directory: URL
  let uploadStagingDirectory: URL
  let logger: KumoLogger?

  func makeMega(for domainIdentifier: String) -> any MegaProtocol {
    let cacheDirectory = directory.appendingPathComponent(domainIdentifier, isDirectory: true)
    try? FileManager.default.createDirectory(
      at: cacheDirectory,
      withIntermediateDirectories: true
    )
    let staging = uploadStagingDirectory.appendingPathComponent(
      domainIdentifier, isDirectory: true)
    // A non-personal label for the SDK's log lines. The domain identifier is
    // random, and the Account's email never reaches the SDK's logger.
    let label = "account-" + domainIdentifier.prefix(8)
    return MegaSDKAdapter(
      cacheDirectory: cacheDirectory,
      accountLabel: label,
      uploadStagingDirectory: staging,
      logger: logger
    )
  }

  func discardMega(for domainIdentifier: String) {
    try? FileManager.default.removeItem(
      at: directory.appendingPathComponent(domainIdentifier, isDirectory: true)
    )
  }
}
