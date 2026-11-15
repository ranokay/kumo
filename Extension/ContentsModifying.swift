@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// The extension's change without content: a rename or a move, and the system's
/// own mtime propagation after an upload. Both need the store, so both wait out
/// a rebuild rather than writing to a store that is being replaced
/// (ADR-0003, ADR-0005, CONF-12).
extension KumoFileProviderExtension {
  /// A change without content. A rename or a move goes to the app, which
  /// applies it on MEGA and answers the resulting row (ADR-0005); anything else
  /// is the system propagating a local mtime change after an upload, which Kumo
  /// acknowledges with its own row so fileproviderd stops retrying it.
  func forwardMetadataModify(
    _ item: NSFileProviderItem,
    changedFields: NSFileProviderItemFields,
    completionHandler:
      @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
  ) -> Progress {
    let renamedOrMoved: NSFileProviderItemFields = [.filename, .parentItemIdentifier]
    guard changedFields.isDisjoint(with: renamedOrMoved) else {
      return forwardChange(item, completionHandler: completionHandler)
    }
    guard isAccountDomain else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return Progress()
    }
    guard let account, let identifier = ItemIdentifier(hex: item.itemIdentifier.rawValue) else {
      // The store is gone or being replaced, so the item cannot be answered yet.
      completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
      return Progress()
    }
    guard !isStoreRebuildInProgress, !account.answersForAnotherStore(identifier) else {
      completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
      return Progress()
    }
    let row: StoredItem
    do {
      guard let found = try account.reader.item(identifier) else {
        completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
        return Progress()
      }
      row = found
    } catch {
      // A read that failed is not a missing item: answering `noSuchItem` would
      // make the system drop the local change (CONF-12).
      logger.error("modifyItem could not read a row", .error(error))
      completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
      return Progress()
    }
    completionHandler(FileProviderItem(ItemPresentation.present(row)), [], false, nil)
    return Progress()
  }

  /// Forwards a rename or a move, including a move to or out of the Trash.
  /// The app answers MEGA's new row, which Finder applies to the file on disk
  /// (ADR-0012).
  func forwardChange(
    _ item: NSFileProviderItem,
    completionHandler:
      @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
  ) -> Progress {
    let progress = Progress(totalUnitCount: -1)
    guard isAccountDomain, let connection else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return progress
    }
    guard !isStoreRebuildInProgress else {
      completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
      return progress
    }
    guard let identifier = ItemIdentifier(hex: item.itemIdentifier.rawValue),
      !item.filename.isEmpty
    else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return progress
    }
    let parent: String?
    if item.parentItemIdentifier == .rootContainer {
      parent = nil
    } else if item.parentItemIdentifier == .trashContainer {
      parent = FinderContainer.trashIdentifier
    } else if ItemIdentifier(hex: item.parentItemIdentifier.rawValue) != nil {
      parent = item.parentItemIdentifier.rawValue
    } else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return progress
    }
    let request = ChangeRequest(
      identifier: identifier,
      parent: parent,
      name: item.filename,
      connection: connection,
      domainIdentifier: domain.identifier.rawValue,
      completion: UploadCompletionBox(completionHandler),
      logger: logger
    )
    DispatchQueue.global(qos: .userInitiated).async {
      performChange(request)
    }
    return progress
  }

}
