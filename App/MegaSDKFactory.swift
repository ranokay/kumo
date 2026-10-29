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
    return MegaSDKAdapter(cacheDirectory: cacheDirectory)
  }

  func discardMega(for domainIdentifier: String) {
    try? FileManager.default.removeItem(
      at: directory.appendingPathComponent(domainIdentifier, isDirectory: true)
    )
  }
}
