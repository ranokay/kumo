@preconcurrency import FileProvider
import Foundation
import KumoLogic
import UniformTypeIdentifiers

/// Maps the logic package's plain item values onto File Provider's types.
final class FileProviderItem: NSObject, NSFileProviderItem {
  let itemIdentifier: NSFileProviderItemIdentifier
  let value: FinderItemValue
  /// The version a partial answer must present: the one the system asked for,
  /// so it never sees the item as remotely changed between two extents
  /// (`NSFileProviderReplicatedExtension.h`, the fetchPartialContents doc).
  private let versionOverride: NSFileProviderItemVersion?

  var parentItemIdentifier: NSFileProviderItemIdentifier {
    value.parentIdentifier.map { NSFileProviderItemIdentifier($0) } ?? .rootContainer
  }

  var filename: String {
    value.filename
  }

  var contentType: UTType {
    if value.kind == .folder {
      return .folder
    }
    let extensionName = (value.filename as NSString).pathExtension
    return UTType(filenameExtension: extensionName) ?? .data
  }

  var documentSize: NSNumber? {
    value.documentSize.map(NSNumber.init(value:))
  }

  var creationDate: Date? {
    value.creationDate
  }

  var contentModificationDate: Date? {
    value.contentModificationDate
  }

  @diagnose(DeprecatedDeclaration, as: ignored)
  var capabilities: NSFileProviderItemCapabilities {
    // AllowsEvicting is deprecated in favour of `contentPolicy`, but the header
    // still says an item without it "will never be evicted", so it stays for
    // Finder's Remove Download and eviction under disk pressure (ADR-0013).
    // The attribute above keeps that one deprecation from failing the build.
    // Adding sub-items is what makes a folder writable in Finder, so the
    // system can hand Kumo a createItem (ADR-0012). A file must allow writing
    // so a saved edit reaches modifyItem. Renaming, reparenting and trashing
    // drive modifyItem without content; deleting drives deleteItem (ADR-0005).
    if value.identifier == FinderContainer.trashIdentifier {
      // The header requires the Trash container to allow adding sub-items and
      // writing (`docs/research/fp-excluded-items.md`).
      return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems, .allowsWriting]
    }
    if value.inTrash {
      // Finder gates File > Put Back on `allowsTrashing` even for an item that
      // is already in the Trash; without it the menu item is greyed out
      // (`docs/research/put-back.md`). The item can also be deleted for good or
      // moved out, which is what put-back asks the provider to do.
      var values: NSFileProviderItemCapabilities = [
        .allowsReading, .allowsWriting, .allowsEvicting, .allowsReparenting,
        .allowsRenaming, .allowsDeleting, .allowsTrashing,
      ]
      if value.kind == .folder {
        values.insert(.allowsContentEnumerating)
        values.insert(.allowsAddingSubItems)
      }
      return values
    }
    if value.kind == .folder {
      return [
        .allowsReading, .allowsContentEnumerating, .allowsEvicting, .allowsAddingSubItems,
        .allowsRenaming, .allowsReparenting, .allowsTrashing, .allowsDeleting,
      ]
    }
    return [
      .allowsReading, .allowsWriting, .allowsEvicting, .allowsRenaming, .allowsReparenting,
      .allowsTrashing, .allowsDeleting,
    ]
  }

  // `contentPolicy` is left at Apple's `.inherited` default: an explicit
  // policy on every item would override what a marked folder hands down, so
  // Keep Downloaded on a folder could never reach its files. The root's
  // default is download-lazily and evictable, which is what unkept files need
  // (ADR-0013). Eviction is requested by the `allowsEvicting` capability above.

  var itemVersion: NSFileProviderItemVersion {
    versionOverride
      ?? NSFileProviderItemVersion(
        contentVersion: value.contentVersion,
        metadataVersion: value.metadataVersion
      )
  }

  init(_ value: FinderItemValue, version: NSFileProviderItemVersion? = nil) {
    self.itemIdentifier = NSFileProviderItemIdentifier(value.identifier)
    self.value = value
    self.versionOverride = version
  }

  init(root displayName: String) {
    self.itemIdentifier = .rootContainer
    self.value = ItemPresentation.root(displayName: displayName)
    self.versionOverride = nil
  }
}
