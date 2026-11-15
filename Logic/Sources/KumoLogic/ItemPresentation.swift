import CryptoKit
import Foundation

/// The raw value of `NSFileProviderTrashContainerItemIdentifier`, which stays in
/// this package so the logic tests can name the Trash without File Provider.
public enum FinderContainer {
  public static let trashIdentifier = "NSFileProviderTrashContainerItemIdentifier"
}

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
  /// True for a direct child of the Rubbish Bin, which Finder shows in its
  /// Trash.
  public let inTrash: Bool

  public init(
    identifier: String,
    parentIdentifier: String?,
    filename: String,
    kind: MegaNodeKind,
    documentSize: Int64?,
    creationDate: Date,
    contentModificationDate: Date?,
    contentVersion: Data,
    metadataVersion: Data,
    inTrash: Bool = false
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
    self.inTrash = inTrash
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
    let parent = item.inTrash ? FinderContainer.trashIdentifier : item.parent?.hex
    return FinderItemValue(
      identifier: item.identifier.hex,
      parentIdentifier: parent,
      filename: item.name,
      kind: item.kind,
      documentSize: item.kind == .file ? item.size : nil,
      creationDate: item.creationDate,
      contentModificationDate: modified,
      contentVersion: Data(
        (contentVersion ?? item.presentedContentVersion ?? item.handle).hex.utf8),
      metadataVersion: metadataVersion(
        name: item.name,
        parent: parent,
        creationDate: item.creationDate,
        modificationDate: modified,
        inTrash: item.inTrash
      ),
      inTrash: item.inTrash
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

  /// The Trash container itself. Its header requires it to allow adding
  /// sub-items and writing (`docs/research/fp-excluded-items.md`).
  public static func trash(displayName: String) -> FinderItemValue {
    FinderItemValue(
      identifier: FinderContainer.trashIdentifier,
      parentIdentifier: nil,
      filename: displayName,
      kind: .folder,
      documentSize: nil,
      creationDate: .distantPast,
      contentModificationDate: .distantPast,
      contentVersion: Data("kumo-trash-v1".utf8),
      metadataVersion: metadataVersion(
        name: "kumo-trash-v1",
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
    modificationDate: Date?,
    inTrash: Bool = false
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
    // Only trashed rows change the encoding, so every other row keeps the
    // metadata version it had before the Trash was synced.
    if inTrash {
      bytes.append(1)
    }
    return Data(SHA256.hash(data: bytes))
  }

  private static func seconds(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970.rounded())
  }
}
