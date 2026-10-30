@preconcurrency import FileProvider
import Foundation
import KumoLogic
import os

// fileproviderd instantiates this class through NSExtensionPrincipalClass.
@objc(KumoFileProviderExtension)
// swiftlint:disable:next unused_declaration superfluous_disable_command
final class KumoFileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
  let domain: NSFileProviderDomain

  private let logger: Logger
  private let variant: Variant?
  private let account: AccountDomain?
  private let isAccountDomain: Bool

  required convenience init(domain: NSFileProviderDomain) {
    self.init(domain: domain, variant: try? Variant.current())
  }

  init(domain: NSFileProviderDomain, variant: Variant?) {
    self.domain = domain
    self.logger = Logger(subsystem: Variant.logSubsystem(), category: "extension")
    self.variant = variant
    self.account = variant.flatMap { AccountDomain(domain: domain, variant: $0) }
    self.isAccountDomain = UUID(uuidString: domain.identifier.rawValue) != nil
    super.init()

    let pid = ProcessInfo.processInfo.processIdentifier
    logger.info(
      "extension pid=\(pid, privacy: .public) home=\(NSHomeDirectory(), privacy: .public) bundle=\(Bundle.main.bundleIdentifier ?? "?", privacy: .public) domain=\(domain.identifier.rawValue, privacy: .public)"
    )
    if let variant {
      logger.info(
        "extension group=\(variant.containerURL.path, privacy: .public) socket=\(variant.socketURL.path, privacy: .public) pid=\(pid, privacy: .public)"
      )
      if let account {
        logger.info(
          "extension store=\(account.reader.url.path, privacy: .public) pid=\(pid, privacy: .public)"
        )
      } else {
        logger.info(
          "extension has no Account store domain=\(domain.identifier.rawValue, privacy: .public) pid=\(pid, privacy: .public)"
        )
      }
      #if KUMO_DEBUG
        logger.info(
          "extension macos27Path=\(self.usesMacOS27Path(), privacy: .public) pid=\(pid, privacy: .public)"
        )
      #endif
    } else {
      logger.error("extension has no app-group container pid=\(pid, privacy: .public)")
    }
  }

  func invalidate() {
    // The extension keeps no enumerator state to release.
  }

  #if KUMO_DEBUG
    /// The switch is read per call, so a running extension sees a runner's
    /// change without being relaunched. The branch keeps the compiler's
    /// availability refinement at the branch site.
    func usesMacOS27Path() -> Bool {
      let forceMacOS26 =
        variant.map { DebugSwitches.read(from: $0.debugSwitchesURL).forceMacOS26 } ?? false
      if #available(macOS 27, *), !forceMacOS26 {
        return true
      }
      return false
    }
  #endif

  func item(
    for identifier: NSFileProviderItemIdentifier,
    request: NSFileProviderRequest,
    completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void
  ) -> Progress {
    if identifier == .rootContainer {
      completionHandler(FileProviderItem(root: domain.displayName), nil)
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

    if isAccountDomain {
      guard let account else {
        completionHandler(nil, NSFileProviderError(.serverUnreachable))
        return Progress()
      }
      guard let itemIdentifier = ItemIdentifier(hex: identifier.rawValue) else {
        completionHandler(nil, NSFileProviderError(.noSuchItem))
        return Progress()
      }
      do {
        guard let row = try account.reader.item(itemIdentifier) else {
          completionHandler(nil, NSFileProviderError(.noSuchItem))
          return Progress()
        }
        completionHandler(FileProviderItem(ItemPresentation.present(row)), nil)
      } catch {
        completionHandler(nil, NSFileProviderError(.serverUnreachable))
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
    if isAccountDomain {
      if containerItemIdentifier == .trashContainer {
        return EmptyEnumerator()
      }
      guard let account else {
        throw NSFileProviderError(.serverUnreachable)
      }
      if let enumerator = try StoreEnumerator.make(
        account: account, container: containerItemIdentifier, logger: logger)
      {
        return enumerator
      }
      return EmptyEnumerator()
    }
    return EmptyEnumerator()
  }
}

final class EmptyEnumerator: NSObject, NSFileProviderEnumerator {
  func invalidate() {
    // The extension keeps no enumerator state to release.
  }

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
