import CryptoKit
import Foundation

/// What Finder sees for one store row. The extension maps these plain values
/// onto File Provider's types and adds nothing of its own.
public struct FinderItemValue: Sendable, Equatable {
  public let identifier: String
  /// nil means `.rootContainer`.
  public let parentIdentifier: String?
  public let filename: String
  public let kind: MegaNodeKind
  public let documentSize: Int64?
  public let creationDate: Date
  public let contentModificationDate: Date?
  public let contentVersion: Data
  public let metadataVersion: Data

  public init(
    identifier: String,
    parentIdentifier: String?,
    filename: String,
    kind: MegaNodeKind,
    documentSize: Int64?,
    creationDate: Date,
    contentModificationDate: Date?,
    contentVersion: Data,
    metadataVersion: Data
  ) {
    self.identifier = identifier
    self.parentIdentifier = parentIdentifier
    self.filename = filename
    self.kind = kind
    self.documentSize = documentSize
    self.creationDate = creationDate
    self.contentModificationDate = contentModificationDate
    self.contentVersion = contentVersion
    self.metadataVersion = metadataVersion
  }
}

public enum ItemPresentation {
  /// The content version is the current MEGA handle, or `contentVersion` when
  /// the call returned bytes for an older handle: the item then describes the
  /// bytes File Provider is about to receive. The metadata version is a
  /// deterministic hash, so it is identical in the app, the extension and every
  /// launch; Swift's `Hasher` is seeded per process and cannot be used here.
  public static func present(
    _ item: StoredItem,
    contentVersion: MegaHandle? = nil
  ) -> FinderItemValue {
    // MEGA reports no modification date for a folder; Finder shows a date for
    // every item, so a folder uses its creation date.
    let modified = item.modificationDate ?? item.creationDate
    return FinderItemValue(
      identifier: item.identifier.hex,
      parentIdentifier: item.parent?.hex,
      filename: item.name,
      kind: item.kind,
      documentSize: item.kind == .file ? item.size : nil,
      creationDate: item.creationDate,
      contentModificationDate: modified,
      contentVersion: Data((contentVersion ?? item.handle).hex.utf8),
      metadataVersion: metadataVersion(
        name: item.name,
        parent: item.parent?.hex,
        creationDate: item.creationDate,
        modificationDate: modified
      )
    )
  }

  public static func root(displayName: String) -> FinderItemValue {
    FinderItemValue(
      identifier: "/",
      parentIdentifier: nil,
      filename: displayName,
      kind: .folder,
      documentSize: nil,
      creationDate: .distantPast,
      contentModificationDate: .distantPast,
      contentVersion: Data("kumo-root-v1".utf8),
      metadataVersion: metadataVersion(
        name: displayName,
        parent: nil,
        creationDate: .distantPast,
        modificationDate: .distantPast
      )
    )
  }

  /// SHA-256 over a canonical, locale-free encoding of the fields Finder uses
  /// to decide an item's metadata changed (ADR-0004, ADR-0006 adds the Access
  /// level later).
  public static func metadataVersion(
    name: String,
    parent: String?,
    creationDate: Date,
    modificationDate: Date?
  ) -> Data {
    var bytes = Data("kumo-item-metadata-v1\n".utf8)
    bytes.append(Data(name.utf8))
    bytes.append(0)
    bytes.append(Data((parent ?? "-").utf8))
    bytes.append(0)
    bytes.append(Data("\(seconds(creationDate))".utf8))
    bytes.append(0)
    if let modificationDate {
      bytes.append(Data("\(seconds(modificationDate))".utf8))
    } else {
      bytes.append(Data("-".utf8))
    }
    return Data(SHA256.hash(data: bytes))
  }

  private static func seconds(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970.rounded())
  }
}
