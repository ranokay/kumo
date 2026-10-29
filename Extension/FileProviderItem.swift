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
    value.kind == .folder
      ? [.allowsReading, .allowsContentEnumerating]
      : [.allowsReading]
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
