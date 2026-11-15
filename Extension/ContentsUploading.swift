@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// Forwards `createItem` and `modifyItem` to the app.
///
/// Only the app writes the item store (ADR-0002). A creation first asks the app
/// to record it and return the identifier; the extension then clones the
/// system's content into the app-group upload staging folder under that
/// identifier and asks the app to upload it. The call completes only once MEGA
/// has the node and the app wrote its row (ADR-0012).
extension KumoFileProviderExtension {
  func forwardCreate(
    basedOn itemTemplate: NSFileProviderItem,
    contents url: URL?,
    deletionConflicted: Bool,
    mayAlreadyExist: Bool,
    completionHandler:
      @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
  ) -> Progress {
    let progress = Progress(totalUnitCount: -1)
    guard isAccountDomain, let connection, let variant else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return progress
    }
    let template = itemTemplate.itemIdentifier.rawValue
    guard template != NSFileProviderItemIdentifier.rootContainer.rawValue,
      !template.isEmpty
    else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return progress
    }
    let parent: ItemIdentifier?
    let inTrash = itemTemplate.parentItemIdentifier == .trashContainer
    if itemTemplate.parentItemIdentifier == .rootContainer || inTrash {
      parent = nil
    } else if let parsed = ItemIdentifier(hex: itemTemplate.parentItemIdentifier.rawValue) {
      parent = parsed
    } else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return progress
    }
    let kind: MegaNodeKind = itemTemplate.contentType == .folder ? .folder : .file
    #if KUMO_DEBUG
      // CONF-10, CONF-7 and CONF-12: the name the system sends on each create, a
      // retry's included, whether the call is a re-import, and whether a
      // working-set deletion met a local edit. Debug builds only.
      logger.info(
        "extension received a create",
        .identifier(template),
        .name(itemTemplate.filename),
        .flag(kind == .folder),
        .flag(deletionConflicted),
        .flag(mayAlreadyExist)
      )
    #endif
    if kind == .file, url == nil, !mayAlreadyExist {
      completionHandler(nil, [], false, CocoaError(.featureUnsupported))
      return progress
    }
    let request = CreateRequest(
      template: template,
      parent: parent,
      name: itemTemplate.filename,
      kind: kind,
      deletionConflicted: deletionConflicted,
      mayAlreadyExist: mayAlreadyExist,
      inTrash: inTrash,
      contents: url,
      connection: connection,
      domainIdentifier: domain.identifier.rawValue,
      stagingURL: variant.uploadStagingURL.appendingPathComponent(
        domain.identifier.rawValue, isDirectory: true),
      progress: ProgressBox(progress),
      completion: UploadCompletionBox(completionHandler),
      logger: logger
    )
    DispatchQueue.global(qos: .userInitiated).async {
      performCreate(request)
    }
    return progress
  }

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
    guard isAccountDomain, let account,
      let identifier = ItemIdentifier(hex: item.itemIdentifier.rawValue)
    else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return Progress()
    }
    guard !account.answersForAnotherStore(identifier) else {
      completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
      return Progress()
    }
    guard let row = try? account.reader.item(identifier) else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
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

  func forwardModify(
    _ item: NSFileProviderItem,
    baseVersion: NSFileProviderItemVersion,
    changedFields: NSFileProviderItemFields,
    contents url: URL?,
    completionHandler:
      @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
  ) -> Progress {
    let progress = Progress(totalUnitCount: -1)
    guard let url else {
      completionHandler(nil, [], false, CocoaError(.featureUnsupported))
      return progress
    }
    guard isAccountDomain, let account, let connection, let variant else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return progress
    }
    guard let identifier = ItemIdentifier(hex: item.itemIdentifier.rawValue) else {
      completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
      return progress
    }
    guard !account.answersForAnotherStore(identifier) else {
      completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
      return progress
    }
    let row: StoredItem
    do {
      guard let found = try account.reader.item(identifier), found.kind == .file else {
        completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
        return progress
      }
      row = found
    } catch {
      logger.error("modifyItem could not read a row", .error(error))
      completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
      return progress
    }
    let renames = changedFields.contains(.filename)
    let moves = changedFields.contains(.parentItemIdentifier)
    let parent: ItemDestination
    if moves {
      if item.parentItemIdentifier == .rootContainer {
        parent = .parent(nil)
      } else if item.parentItemIdentifier == .trashContainer {
        parent = .trash
      } else if let parsed = ItemIdentifier(hex: item.parentItemIdentifier.rawValue) {
        parent = .parent(parsed)
      } else {
        completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
        return progress
      }
    } else {
      parent = row.inTrash ? .trash : .parent(row.parent)
    }
    let target: ItemDestination = row.inTrash ? .trash : .parent(row.parent)
    let request = ModifyRequest(
      identifier: identifier,
      row: row,
      version: SocketItemVersion(baseVersion: baseVersion),
      name: renames ? item.filename : row.name,
      destination: parent,
      renames: renames,
      moves: moves,
      targetDestination: target,
      contents: url,
      connection: connection,
      domainIdentifier: domain.identifier.rawValue,
      stagingURL: variant.uploadStagingURL.appendingPathComponent(
        domain.identifier.rawValue, isDirectory: true),
      progress: ProgressBox(progress),
      completion: UploadCompletionBox(completionHandler),
      logger: logger
    )
    DispatchQueue.global(qos: .userInitiated).async {
      performModify(request)
    }
    return progress
  }
}

/// One `modifyItem` call's inputs.
private struct ModifyRequest: Sendable {
  let identifier: ItemIdentifier
  let row: StoredItem
  /// The version Finder saved from, which the conflict checks compare with
  /// MEGA's current one (ADR-0005).
  let version: SocketItemVersion?
  /// What the call asks the item to be after the save.
  let name: String
  let destination: ItemDestination
  let renames: Bool
  let moves: Bool
  /// Where the content uploads: the row's current folder or the Trash.
  let targetDestination: ItemDestination
  let contents: URL
  let connection: AppConnection
  let domainIdentifier: String
  let stagingURL: URL
  let progress: ProgressBox
  let completion: UploadCompletionBox
  let logger: KumoLogger
}

/// One `modifyItem` call that carries no content.
private struct ChangeRequest: Sendable {
  let identifier: ItemIdentifier
  /// nil is the Drive root and the Trash container's raw value is the Trash.
  let parent: String?
  let name: String
  let connection: AppConnection
  let domainIdentifier: String
  let completion: UploadCompletionBox
  let logger: KumoLogger
}

/// One `createItem` call's inputs, so the background work captures values
/// rather than the extension. Its re-import half lives in `ReimportForwarding`.
struct CreateRequest: Sendable {
  let template: String
  let parent: ItemIdentifier?
  let name: String
  let kind: MegaNodeKind
  /// The system is re-creating a local edit whose cloud item was deleted from
  /// the working set (ADR-0005, CONF-7).
  let deletionConflicted: Bool
  /// The system is re-offering an item that is already on disk after the store
  /// was lost, so the app first matches it to a row of the rebuilt store
  /// (ADR-0003, CONF-12).
  let mayAlreadyExist: Bool
  /// The item is a direct child of the Trash container, which has no parent
  /// identifier of the Drive's kind.
  let inTrash: Bool
  let contents: URL?
  let connection: AppConnection
  let domainIdentifier: String
  let stagingURL: URL
  let progress: ProgressBox
  let completion: UploadCompletionBox
  let logger: KumoLogger
}

private func performCreate(_ request: CreateRequest) {
  do {
    if request.mayAlreadyExist, try answerReimport(request) {
      return
    }
    let identifierHex = try request.connection.beginCreation(
      id: UUID(),
      domain: request.domainIdentifier,
      template: request.template,
      parent: request.parent?.hex,
      name: request.name,
      kind: request.kind,
      deletionConflicted: request.deletionConflicted
    )
    guard let identifier = ItemIdentifier(hex: identifierHex) else {
      throw AppConnection.Failure.malformedAnswer
    }
    var staged: URL?
    if request.kind == .file {
      guard let contents = request.contents else { throw CocoaError(.fileNoSuchFile) }
      let destination = request.stagingURL.appendingPathComponent(identifier.hex)
      // A replay clones the current content over whatever a crash left in
      // staging, so a stale clone never uploads in its place.
      try FileCloner.replaceClone(from: contents, to: destination)
      staged = destination
      request.progress.progress.totalUnitCount = fileSize(of: destination)
    }
    let item = try request.connection.upload(
      .upload(
        id: UUID(),
        domain: request.domainIdentifier,
        item: identifier.hex,
        template: request.template,
        parent: request.parent?.hex,
        name: request.name,
        renames: true,
        moves: true,
        targetParent: request.parent?.hex,
        targetName: request.name,
        kind: request.kind == .folder ? "folder" : "file",
        path: staged?.path,
        version: nil
      )
    ) { transferred, total in
      request.progress.progress.completedUnitCount = transferred
      if total > 0 {
        request.progress.progress.totalUnitCount = total
      }
    }
    request.completion.call(
      FileProviderItem(ItemPresentation.present(item.stored)), [], false, nil)
  } catch {
    request.logger.error(
      "createItem failed",
      .identifier(request.template),
      .error(error)
    )
    request.completion.call(nil, [], false, uploadError(error))
  }
}

private func performModify(_ request: ModifyRequest) {
  do {
    let destination = request.stagingURL.appendingPathComponent(request.identifier.hex)
    // Always the content this call handed over, never an older clone.
    try FileCloner.replaceClone(from: request.contents, to: destination)
    request.progress.progress.totalUnitCount = fileSize(of: destination)
    let uploaded = try request.connection.upload(
      .upload(
        id: UUID(),
        domain: request.domainIdentifier,
        item: request.identifier.hex,
        template: nil,
        parent: uploadParent(request.destination),
        name: request.name,
        renames: request.renames,
        moves: request.moves,
        targetParent: uploadParent(request.targetDestination),
        targetName: request.row.name,
        kind: "file",
        path: destination.path,
        version: request.version
      )
    ) { transferred, total in
      request.progress.progress.completedUnitCount = transferred
      if total > 0 {
        request.progress.progress.totalUnitCount = total
      }
    }
    request.completion.call(
      FileProviderItem(ItemPresentation.present(uploaded.stored)), [], false, nil)
  } catch {
    request.logger.error(
      "modifyItem failed",
      .identifier(request.identifier.hex),
      .error(error)
    )
    request.completion.call(nil, [], false, uploadError(error))
  }
}

private func performChange(_ request: ChangeRequest) {
  do {
    let row = try request.connection.modify(
      id: UUID(),
      domain: request.domainIdentifier,
      item: request.identifier.hex,
      parent: request.parent,
      name: request.name
    )
    request.completion.call(
      FileProviderItem(ItemPresentation.present(row.stored)), [], false, nil)
  } catch {
    request.logger.error(
      "modifyItem failed",
      .identifier(request.identifier.hex),
      .error(error)
    )
    request.completion.call(nil, [], false, uploadError(error))
  }
}

private func fileSize(of url: URL) -> Int64 {
  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
  return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
}

/// The File Provider error an app failure maps to (ADR-0012).
func uploadError(_ error: any Error) -> any Error {
  switch error {
  case AppConnection.Failure.collision(let item):
    // The header says a path collision uses `fileProviderErrorForCollisionWithItem:`,
    // and the system then bounces one of the items (renaming it). Carrying the
    // existing item is what tells the system which item it met.
    return NSError.fileProviderErrorForCollision(
      with: FileProviderItem(ItemPresentation.present(item.stored)))
  case AppConnection.Failure.rejectedDeletion(let item):
    // The header says this code is built with
    // `fileProviderErrorForRejectedDeletionOfItem:`, and the system re-creates
    // the item from the item the error carries (`NSFileProviderError.h:51-54`,
    // `NSFileProviderReplicatedExtension.h:805-812`).
    return NSError.fileProviderErrorForRejectedDeletion(
      of: FileProviderItem(ItemPresentation.present(item.stored)))
  case AppConnection.Failure.uploadFailed(let code):
    switch code {
    case .serverUnreachable:
      return NSFileProviderError(.serverUnreachable)
    case .notAuthenticated:
      return NSFileProviderError(.notAuthenticated)
    case .insufficientQuota:
      return NSFileProviderError(.insufficientQuota)
    case .cannotSynchronize:
      return NSFileProviderError(.cannotSynchronize)
    case .directoryNotEmpty:
      return NSFileProviderError(.directoryNotEmpty)
    case .noSuchItem:
      // The item MEGA deleted is gone, so the system re-creates the local
      // edit with a `.deletionConflicted` create (ADR-0005, CONF-7).
      return NSFileProviderError(.noSuchItem)
    case .deletionRejected:
      // The system puts the deleted item back on disk (ADR-0005, CONF-7).
      return NSFileProviderError(.deletionRejected)
    }
  case AppConnection.Failure.cancelled:
    return NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
  default:
    return NSFileProviderError(.serverUnreachable)
  }
}

/// The File Provider completion handler may run on any queue, and its type is
/// not Sendable, so the upload carries it in this box.
nonisolated final class UploadCompletionBox: @unchecked Sendable {
  private let store: (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void

  init(
    _ store: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void
  ) {
    self.store = store
  }

  func call(
    _ item: NSFileProviderItem?,
    _ fields: NSFileProviderItemFields,
    _ shouldFetchContent: Bool,
    _ error: (any Error)?
  ) {
    store(item, fields, shouldFetchContent, error)
  }
}

private func uploadParent(_ destination: ItemDestination) -> String? {
  switch destination {
  case .trash: return FinderContainer.trashIdentifier
  case .parent(let identifier): return identifier?.hex
  }
}
