@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// Lists one folder or one file from the item store. Folder and single-item
/// enumerators report no changes; every change reaches Finder through the
/// working set (ADR-0004).
final class StoreEnumerator: NSObject, NSFileProviderEnumerator {
  private enum Content {
    case folder(ItemIdentifier?)
    case trash
    case empty
  }

  private let reader: ItemStoreReader
  private let content: Content
  private let logger: KumoLogger

  /// The Trash's enumerator lists the Rubbish Bin's direct children, the same
  /// rows the working set shows with the trash container as their parent
  /// (ADR-0005).
  static func makeTrash(account: AccountDomain, logger: KumoLogger) throws -> StoreEnumerator {
    do {
      _ = try account.reader.anchor()
    } catch {
      logger.error("extension could not read the store's anchor", .error(error))
      throw NSFileProviderError(.serverUnreachable)
    }
    return StoreEnumerator(account: account, content: .trash, logger: logger)
  }

  static func make(
    account: AccountDomain,
    container: NSFileProviderItemIdentifier,
    logger: KumoLogger
  ) throws -> StoreEnumerator? {
    if container == .rootContainer {
      do {
        _ = try account.reader.anchor()
      } catch {
        logger.error("extension could not read the store's anchor", .error(error))
        throw NSFileProviderError(.serverUnreachable)
      }
      return StoreEnumerator(account: account, content: .folder(nil), logger: logger)
    }
    guard let identifier = ItemIdentifier(hex: container.rawValue) else {
      throw NSFileProviderError(.noSuchItem)
    }
    // An identifier from the store a rebuild replaced: fileproviderd still holds
    // it while its disk import runs, and an empty page here would make it drop
    // the folder's children (CONF-12).
    guard !account.answersForAnotherStore(identifier) else {
      throw NSFileProviderError(.serverUnreachable)
    }
    do {
      guard let row = try account.reader.item(identifier) else {
        throw NSFileProviderError(.noSuchItem)
      }
      let content: Content = row.kind == .folder ? .folder(identifier) : .empty
      return StoreEnumerator(account: account, content: content, logger: logger)
    } catch let error as NSFileProviderError {
      throw error
    } catch {
      logger.error("extension could not read a folder row", .error(error))
      throw NSFileProviderError(.serverUnreachable)
    }
  }

  private init(account: AccountDomain, content: Content, logger: KumoLogger) {
    self.reader = account.reader
    self.content = content
    self.logger = logger
  }

  func invalidate() {
    // The enumerator holds no resources to release.
  }

  func enumerateItems(
    for observer: any NSFileProviderEnumerationObserver,
    startingAt page: NSFileProviderPage
  ) {
    do {
      let after = try ExtensionPageToken.decode(page, reader: reader)
      let limit = max(observer.suggestedPageSize ?? 500, 1)
      let result: ItemPage
      switch content {
      case .folder(let parent):
        result = try reader.page(parent: parent, after: after, limit: limit)
      case .trash:
        result = try reader.trashPage(after: after, limit: limit)
      case .empty:
        result = ItemPage(items: [], next: nil)
      }

      observer.didEnumerate(result.items.map { FileProviderItem(ItemPresentation.present($0)) })
      observer.finishEnumerating(
        upTo: result.next.map { NSFileProviderPage(ExtensionPageToken.encode($0)) }
      )
      logger.info(
        "extension enumerated",
        .count(result.items.count),
        .flag(result.next != nil)
      )
    } catch is ExtensionPageError {
      observer.finishEnumeratingWithError(NSFileProviderError(.pageExpired))
      logger.error("extension page expired")
    } catch {
      observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
      logger.error(
        "extension enumeration failed",
        .error(error)
      )
    }
  }

  /// Every change reaches Finder through the working set, so a folder reports
  /// none and moves the system to the store's current anchor. The system
  /// still calls this for open folders, and an enumerator without it fails
  /// those calls as unreachable, which marks the whole Drive offline: opening
  /// a Placeholder then fails before the extension is asked for its contents.
  func enumerateChanges(
    for observer: any NSFileProviderChangeObserver,
    from anchor: NSFileProviderSyncAnchor
  ) {
    do {
      let current = try reader.anchor()
      guard let requested = ItemStoreAnchor(data: anchor.rawValue),
        requested.epoch == current.epoch
      else {
        observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
        return
      }
      observer.finishEnumeratingChanges(
        upTo: NSFileProviderSyncAnchor(current.data),
        moreComing: false
      )
    } catch {
      observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
      logger.error("extension folder change enumeration failed", .error(error))
    }
  }

  func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
    completionHandler((try? reader.anchor()).map { NSFileProviderSyncAnchor($0.data) })
  }
}

/// The working set's enumerator: every item, plus the change journal above the
/// system's anchor. It is stateless between calls; each call reads the store's
/// current anchor and pages up to `suggestedBatchSize` changes, so a page can
/// end at any change and the next call continues exactly there (ADR-0004).
final class WorkingSetEnumerator: NSObject, NSFileProviderEnumerator {
  private let reader: ItemStoreReader
  private let logger: KumoLogger

  static func make(account: AccountDomain, logger: KumoLogger) throws -> WorkingSetEnumerator {
    do {
      _ = try account.reader.anchor()
    } catch {
      logger.error("extension could not read the store's anchor", .error(error))
      throw NSFileProviderError(.serverUnreachable)
    }
    return WorkingSetEnumerator(reader: account.reader, logger: logger)
  }

  private init(reader: ItemStoreReader, logger: KumoLogger) {
    self.reader = reader
    self.logger = logger
  }

  func invalidate() {
    // The enumerator holds no resources to release.
  }

  func enumerateItems(
    for observer: any NSFileProviderEnumerationObserver,
    startingAt page: NSFileProviderPage
  ) {
    do {
      let after = try ExtensionPageToken.decode(page, reader: reader)
      let limit = max(observer.suggestedPageSize ?? 500, 1)
      let result = try reader.allItems(after: after, limit: limit)
      observer.didEnumerate(result.items.map { FileProviderItem(ItemPresentation.present($0)) })
      observer.finishEnumerating(
        upTo: result.next.map { NSFileProviderPage(ExtensionPageToken.encode($0)) }
      )
      logger.info(
        "extension enumerated the working set",
        .count(result.items.count),
        .flag(result.next != nil)
      )
    } catch is ExtensionPageError {
      observer.finishEnumeratingWithError(NSFileProviderError(.pageExpired))
    } catch {
      observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
    }
  }

  func enumerateChanges(
    for observer: any NSFileProviderChangeObserver,
    from anchor: NSFileProviderSyncAnchor
  ) {
    do {
      guard let requested = ItemStoreAnchor(data: anchor.rawValue) else {
        throw ItemStoreError.syncAnchorExpired
      }
      let current = try reader.anchor()
      let page = try reader.changes(
        after: requested,
        current: current,
        limit: max(observer.suggestedBatchSize ?? 500, 1)
      )
      if !page.items.isEmpty {
        observer.didUpdate(
          page.items.map { FileProviderItem(ItemPresentation.present($0)) })
      }
      if !page.deleted.isEmpty {
        observer.didDeleteItems(
          withIdentifiers: page.deleted.map { NSFileProviderItemIdentifier($0.hex) })
      }
      observer.finishEnumeratingChanges(
        upTo: NSFileProviderSyncAnchor(page.anchor.data),
        moreComing: page.moreComing
      )
      logger.info(
        "extension enumerated changes",
        .count(page.items.count + page.deleted.count),
        .flag(page.moreComing)
      )
    } catch ItemStoreError.syncAnchorExpired {
      observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
      logger.error("extension change anchor expired")
    } catch {
      observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
      logger.error(
        "extension change enumeration failed",
        .error(error)
      )
    }
  }

  func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
    guard let anchor = try? reader.anchor() else {
      completionHandler(nil)
      return
    }
    completionHandler(NSFileProviderSyncAnchor(anchor.data))
  }
}
