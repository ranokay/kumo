@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// Lists an Account's working set or one folder from the item store. The
/// extension needs nothing from the app to answer (ADR-0002).
final class StoreEnumerator: NSObject, NSFileProviderEnumerator {
  private enum Content {
    case workingSet
    case folder(ItemIdentifier?)
    case empty
  }

  private let reader: ItemStoreReader
  private let content: Content
  private let logger: KumoLogger

  static func make(
    account: AccountDomain,
    container: NSFileProviderItemIdentifier,
    logger: KumoLogger
  ) throws -> StoreEnumerator? {
    // Kumo does not serve the Trash yet; an empty listing is intentional there.
    if container == .trashContainer {
      return nil
    }
    if container == .workingSet || container == .rootContainer {
      do {
        _ = try account.reader.anchor()
      } catch {
        throw NSFileProviderError(.serverUnreachable)
      }
      let content: Content = container == .workingSet ? .workingSet : .folder(nil)
      return StoreEnumerator(account: account, content: content, logger: logger)
    }
    guard let identifier = ItemIdentifier(hex: container.rawValue) else {
      throw NSFileProviderError(.noSuchItem)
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
      case .workingSet:
        result = try reader.allItems(after: after, limit: limit)
      case .folder(let parent):
        result = try reader.page(parent: parent, after: after, limit: limit)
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
        .error(domain: "fileprovider", code: 0, description: String(describing: error))
      )
    }
  }

  func enumerateChanges(
    for observer: any NSFileProviderChangeObserver,
    from anchor: NSFileProviderSyncAnchor
  ) {
    // The store has no change journal yet. A full fetch writes every row before
    // the domain exists, so an anchor from this epoch is already current; an
    // older epoch must rescan (ADR-0004).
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
