@preconcurrency import FileProvider
import Foundation
import KumoLogic
import UniformTypeIdentifiers

/// Maps the logic package's plain item values onto File Provider's types.
final class FileProviderItem: NSObject, NSFileProviderItem {
  let itemIdentifier: NSFileProviderItemIdentifier
  let value: FinderItemValue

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

  var capabilities: NSFileProviderItemCapabilities {
    // AllowsEvicting is deprecated in favour of `contentPolicy`, but the header
    // still says an item without it "will never be evicted", so it stays for
    // Finder's Remove Download and eviction under disk pressure (ADR-0013).
    value.kind == .folder
      ? [.allowsReading, .allowsContentEnumerating, .allowsEvicting]
      : [.allowsReading, .allowsEvicting]
  }

  /// Unkept files stay evictable, so Finder's Remove Download and the system's
  /// disk-pressure cleanup can free their bytes (ADR-0013).
  var contentPolicy: NSFileProviderContentPolicy {
    .downloadLazily
  }

  var itemVersion: NSFileProviderItemVersion {
    NSFileProviderItemVersion(
      contentVersion: value.contentVersion,
      metadataVersion: value.metadataVersion
    )
  }

  init(_ value: FinderItemValue) {
    self.itemIdentifier = NSFileProviderItemIdentifier(value.identifier)
    self.value = value
  }

  init(root displayName: String) {
    self.itemIdentifier = .rootContainer
    self.value = ItemPresentation.root(displayName: displayName)
  }
}
