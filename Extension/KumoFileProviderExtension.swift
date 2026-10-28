@preconcurrency import FileProvider
import Foundation
import KumoLogic
import UniformTypeIdentifiers
import os

// fileproviderd instantiates this class through NSExtensionPrincipalClass.
@objc(KumoFileProviderExtension)
// swiftlint:disable:next unused_declaration
final class KumoFileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
  let domain: NSFileProviderDomain

  private let logger: Logger
  private let variant: Variant?

  required init(domain: NSFileProviderDomain) {
    self.domain = domain
    self.logger = Logger(subsystem: Variant.logSubsystem(), category: "extension")
    self.variant = try? Variant.current()
    super.init()

    let pid = ProcessInfo.processInfo.processIdentifier
    logger.info(
      "extension pid=\(pid, privacy: .public) home=\(NSHomeDirectory(), privacy: .public) bundle=\(Bundle.main.bundleIdentifier ?? "?", privacy: .public) domain=\(domain.identifier.rawValue, privacy: .public)"
    )
    if let variant {
      logger.info(
        "extension group=\(variant.containerURL.path, privacy: .public) socket=\(variant.socketURL.path, privacy: .public) pid=\(pid, privacy: .public)"
      )
    } else {
      logger.error("extension has no app-group container pid=\(pid, privacy: .public)")
    }
  }

  func invalidate() {}

  func item(
    for identifier: NSFileProviderItemIdentifier,
    request: NSFileProviderRequest,
    completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void
  ) -> Progress {
    if identifier == .rootContainer {
      completionHandler(DebugDriveItem.root(displayName: domain.displayName), nil)
      return Progress()
    }

    if let result = DebugDriveHooks.item(
      for: identifier,
      in: domain,
      variant: variant,
      logger: logger
    ) {
      switch result {
      case .success(let item):
        completionHandler(item, nil)
      case .failure(let error):
        completionHandler(nil, error)
      }
      return Progress()
    }

    completionHandler(nil, NSFileProviderError(.noSuchItem))
    return Progress()
  }

  func fetchContents(
    for itemIdentifier: NSFileProviderItemIdentifier,
    version requestedVersion: NSFileProviderItemVersion?,
    request: NSFileProviderRequest,
    completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
  ) -> Progress {
    if let result = DebugDriveHooks.contents(
      for: itemIdentifier,
      in: domain,
      variant: variant,
      logger: logger
    ) {
      switch result {
      case .success(let (url, item)):
        completionHandler(url, item, nil)
      case .failure(let error):
        completionHandler(nil, nil, error)
      }
      return Progress()
    }

    completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
    return Progress()
  }

  func createItem(
    basedOn itemTemplate: NSFileProviderItem,
    fields: NSFileProviderItemFields,
    contents url: URL?,
    options: NSFileProviderCreateItemOptions = [],
    request: NSFileProviderRequest,
    completionHandler:
      @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
  ) -> Progress {
    completionHandler(nil, [], false, CocoaError(.featureUnsupported))
    return Progress()
  }

  // The File Provider protocol fixes this signature.
  // swiftlint:disable:next function_parameter_count
  func modifyItem(
    _ item: NSFileProviderItem,
    baseVersion version: NSFileProviderItemVersion,
    changedFields: NSFileProviderItemFields,
    contents newContents: URL?,
    options: NSFileProviderModifyItemOptions = [],
    request: NSFileProviderRequest,
    completionHandler:
      @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
  ) -> Progress {
    completionHandler(nil, [], false, CocoaError(.featureUnsupported))
    return Progress()
  }

  func deleteItem(
    identifier: NSFileProviderItemIdentifier,
    baseVersion version: NSFileProviderItemVersion,
    options: NSFileProviderDeleteItemOptions = [],
    request: NSFileProviderRequest,
    completionHandler: @escaping (Error?) -> Void
  ) -> Progress {
    completionHandler(CocoaError(.featureUnsupported))
    return Progress()
  }

  func enumerator(
    for containerItemIdentifier: NSFileProviderItemIdentifier,
    request: NSFileProviderRequest
  ) throws -> NSFileProviderEnumerator {
    if let enumerator = DebugDriveHooks.enumerator(in: domain, variant: variant, logger: logger) {
      return enumerator
    }
    return EmptyEnumerator()
  }
}

final class DebugDriveItem: NSObject, NSFileProviderItem {
  var itemIdentifier: NSFileProviderItemIdentifier = .rootContainer
  var parentItemIdentifier: NSFileProviderItemIdentifier = .rootContainer
  var filename = ""
  var contentType: UTType = .data
  var documentSize: NSNumber?
  var capabilities: NSFileProviderItemCapabilities = []
  var contentVersion = Data("1".utf8)

  var itemVersion: NSFileProviderItemVersion {
    NSFileProviderItemVersion(
      contentVersion: contentVersion,
      metadataVersion: Data("1".utf8)
    )
  }

  override init() {
    super.init()
  }

  static func root(displayName: String) -> DebugDriveItem {
    let item = DebugDriveItem()
    item.filename = displayName
    item.contentType = .folder
    item.capabilities = [.allowsReading, .allowsContentEnumerating]
    item.contentVersion = Data("root".utf8)
    return item
  }
}

final class EmptyEnumerator: NSObject, NSFileProviderEnumerator {
  func invalidate() {}

  func enumerateItems(
    for observer: NSFileProviderEnumerationObserver,
    startingAt page: NSFileProviderPage
  ) {
    observer.didEnumerate([])
    observer.finishEnumerating(upTo: nil)
  }

  func enumerateChanges(
    for observer: NSFileProviderChangeObserver,
    from anchor: NSFileProviderSyncAnchor
  ) {
    observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
  }

  func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
    completionHandler(nil)
  }
}
