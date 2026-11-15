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

extension AccountDomain {
  /// Whether the identifier belongs to the store a rebuild replaced. A store
  /// that was never rebuilt answers `noSuchItem` for an identifier it never
  /// minted, as it always has; one that was rebuilt knows its identifiers were
  /// replaced, and fileproviderd still holds the old ones while its disk import
  /// runs (`NSFileProviderManager.h`: the re-import's completion comes when the
  /// import is initiated, not when it ends). Every such call answers retryably,
  /// because `noSuchItem` would make the system drop the file on disk, edits
  /// included (ADR-0003, CONF-12).
  func answersForAnotherStore(_ identifier: ItemIdentifier) -> Bool {
    guard (try? reader.wasRebuilt()) == true else { return false }
    return (try? reader.knows(identifier)) == false
  }
}
