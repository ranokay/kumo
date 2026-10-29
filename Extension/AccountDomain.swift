@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// An Account domain's read-only view of its item store. The store is keyed by
/// the random domain identifier alone, so the extension never needs the app or
/// the Account registry to browse.
struct AccountDomain {
  let identifier: String
  let displayName: String
  let reader: ItemStoreReader

  init?(domain: NSFileProviderDomain, variant: Variant) {
    guard UUID(uuidString: domain.identifier.rawValue) != nil else { return nil }
    let reader = ItemStoreReader(url: variant.storeURL(forDomain: domain.identifier.rawValue))
    guard FileManager.default.fileExists(atPath: reader.url.path) else { return nil }
    self.identifier = domain.identifier.rawValue
    self.displayName = domain.displayName
    self.reader = reader
  }
}
