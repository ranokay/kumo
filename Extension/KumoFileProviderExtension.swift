@preconcurrency import FileProvider
import Foundation
import KumoLogic

// fileproviderd instantiates this class through NSExtensionPrincipalClass.
@objc(KumoFileProviderExtension)
// swiftlint:disable:next unused_declaration superfluous_disable_command
final class KumoFileProviderExtension:
  NSObject, NSFileProviderReplicatedExtension, NSFileProviderThumbnailing,
  NSFileProviderPartialContentFetching
{
  let domain: NSFileProviderDomain

  let logger: KumoLogger
  let variant: Variant?
  let account: AccountDomain?
  let isAccountDomain: Bool
  let connection: AppConnection?

  required convenience init(domain: NSFileProviderDomain) {
    self.init(domain: domain, variant: try? Variant.current())
  }

  convenience init(domain: NSFileProviderDomain, variant: Variant?) {
    self.init(
      domain: domain,
      variant: variant,
      connection: variant.map { AppConnection.standard(variant: $0) }
    )
  }

  init(domain: NSFileProviderDomain, variant: Variant?, connection: AppConnection?) {
    self.domain = domain
    self.logger = KumoLogger.shared
    self.variant = variant
    self.connection = connection
    self.account = variant.flatMap { AccountDomain(domain: domain, variant: $0) }
    self.isAccountDomain = UUID(uuidString: domain.identifier.rawValue) != nil
    super.init()

    logger.info(
      "extension started",
      .path(NSHomeDirectory()),
      .identifier(Bundle.main.bundleIdentifier ?? "?"),
      .identifier(domain.identifier.rawValue)
    )
    if let variant {
      logger.start(directory: variant.logsURL)
      logger.debug("extension logging started", .path(variant.containerURL.path))
      logger.info(
        "extension found its app group",
        .path(variant.containerURL.path),
        .path(variant.socketURL.path)
      )
      if let account {
        logger.info("extension found its Account store", .path(account.reader.url.path))
      } else {
        logger.info("extension has no Account store")
      }
      #if KUMO_DEBUG
        logger.info("extension path choice", .flag(self.usesMacOS27Path()))
      #endif
    } else {
      logger.error("extension has no app-group container")
    }
  }

  func invalidate() {
    // The extension keeps no enumerator state to release.
  }

  /// Whether the Account's item store is being rebuilt. Until the system begins
  /// its re-import, the new store holds identifiers fileproviderd has not
  /// adopted, so a read must wait instead of answering `noSuchItem` or an empty
  /// page: either would make the system drop the files on disk, edits included
  /// (ADR-0003, CONF-12).
  var isStoreRebuildInProgress: Bool {
    guard let variant, isAccountDomain else { return false }
    return RebuildMarker(
      storeURL: variant.storeURL(forDomain: domain.identifier.rawValue)
    ).isSet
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

    if identifier == .trashContainer {
      completionHandler(FileProviderItem(ItemPresentation.trash(displayName: "Trash")), nil)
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
      guard !isStoreRebuildInProgress else {
        completionHandler(nil, NSFileProviderError(.serverUnreachable))
        return Progress()
      }
      guard let account else {
        completionHandler(nil, NSFileProviderError(.serverUnreachable))
        return Progress()
      }
      guard let itemIdentifier = ItemIdentifier(hex: identifier.rawValue) else {
        completionHandler(nil, NSFileProviderError(.noSuchItem))
        return Progress()
      }
      guard !account.answersForAnotherStore(itemIdentifier) else {
        completionHandler(nil, NSFileProviderError(.serverUnreachable))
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

    guard isAccountDomain, let account, let connection else {
      completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
      return Progress()
    }
    guard !isStoreRebuildInProgress else {
      completionHandler(nil, nil, NSFileProviderError(.serverUnreachable))
      return Progress()
    }
    guard let item = ItemIdentifier(hex: itemIdentifier.rawValue) else {
      completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
      return Progress()
    }
    guard !account.answersForAnotherStore(item) else {
      completionHandler(nil, nil, NSFileProviderError(.serverUnreachable))
      return Progress()
    }
    let row: StoredItem
    do {
      guard let found = try account.reader.item(item), found.kind == .file else {
        completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
        return Progress()
      }
      row = found
    } catch {
      logger.error("extension could not read an item row", .error(error))
      completionHandler(nil, nil, NSFileProviderError(.serverUnreachable))
      return Progress()
    }

    return forwardContents(
      row: row,
      item: item,
      connection: connection,
      completionHandler: completionHandler
    )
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
    forwardCreate(
      basedOn: itemTemplate,
      contents: url,
      deletionConflicted: options.contains(.deletionConflicted),
      mayAlreadyExist: options.contains(.mayAlreadyExist),
      completionHandler: completionHandler
    )
  }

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
    #if KUMO_DEBUG
      // CONF-11: which name and fields the system sends with a modify. Debug builds only.
      logger.info(
        "modify received",
        .identifier(item.itemIdentifier.rawValue),
        .name(item.filename),
        .flag(changedFields.contains(.filename)),
        .flag(changedFields.contains(.parentItemIdentifier)),
        .flag(changedFields.contains(.contents))
      )
    #endif
    if changedFields.contains(.extendedAttributes) {
      logger.info(
        "modifyItem received extended attributes",
        .identifier(item.itemIdentifier.rawValue),
        .answer(item.extendedAttributes?.keys.sorted().joined(separator: ",") ?? "")
      )
    }
    if newContents == nil {
      // The system propagates a local mtime change after an upload this way.
      // Kumo has nothing to store for it, and refusing would keep fileproviderd
      // retrying the item forever.
      return forwardMetadataModify(
        item,
        changedFields: changedFields,
        completionHandler: completionHandler
      )
    } else {
      return forwardModify(
        item,
        baseVersion: version,
        changedFields: changedFields,
        contents: newContents,
        completionHandler: completionHandler
      )
    }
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
        guard let account else {
          logger.error("extension has no Account store to enumerate")
          throw NSFileProviderError(.serverUnreachable)
        }
        guard !isStoreRebuildInProgress else {
          throw NSFileProviderError(.serverUnreachable)
        }
        return try StoreEnumerator.makeTrash(account: account, logger: logger)
      }
      guard let account else {
        logger.error("extension has no Account store to enumerate")
        throw NSFileProviderError(.serverUnreachable)
      }
      guard !isStoreRebuildInProgress else {
        // An empty page here would make the system drop every item in the
        // folder, so the rebuild answers retryably instead (CONF-12).
        throw NSFileProviderError(.serverUnreachable)
      }
      if containerItemIdentifier == .workingSet {
        return try WorkingSetEnumerator.make(account: account, logger: logger)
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
}
