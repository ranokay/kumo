@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// Forwards `deleteItem` to the app (ADR-0002, ADR-0005). The call completes
/// once MEGA has the move to the Rubbish Bin or the permanent delete, so a
/// failure leaves the deletion pending for the system to retry.
struct DeleteRequest: Sendable {
  let identifier: ItemIdentifier
  let recursive: Bool
  let version: SocketItemVersion?
  let connection: AppConnection
  let domainIdentifier: String
  let completion: DeleteCompletionBox
  let logger: KumoLogger
}

func performDelete(_ request: DeleteRequest) {
  do {
    try request.connection.delete(
      id: UUID(),
      domain: request.domainIdentifier,
      item: request.identifier.hex,
      recursive: request.recursive,
      version: request.version
    )
    request.completion.call(nil)
  } catch {
    request.logger.error(
      "deleteItem failed",
      .identifier(request.identifier.hex),
      .error(error)
    )
    request.completion.call(uploadError(error))
  }
}

extension SocketItemVersion {
  /// The version Finder deleted, or nil when the system has no synced version
  /// for the item yet.
  init?(baseVersion: NSFileProviderItemVersion) {
    let beforeFirstSync = NSFileProviderItemVersion.beforeFirstSyncComponent
    guard
      baseVersion.contentVersion != beforeFirstSync,
      baseVersion.metadataVersion != beforeFirstSync
    else {
      return nil
    }
    self.init(
      content: baseVersion.contentVersion,
      metadata: baseVersion.metadataVersion)
  }
}

/// The deletion's completion handler may run on any queue, and its type is not
/// Sendable, so the call carries it in this box.
nonisolated final class DeleteCompletionBox: @unchecked Sendable {
  private let store: ((any Error)?) -> Void

  init(_ store: @escaping ((any Error)?) -> Void) {
    self.store = store
  }

  func call(_ error: (any Error)?) {
    store(error)
  }
}

extension KumoFileProviderExtension {
  /// Kumo deletes through the app: outside the Rubbish Bin that moves the item
  /// there and the working set brings it back as a Trash item; inside the bin
  /// the item is deleted for good (ADR-0005).
  func deleteItem(
    identifier: NSFileProviderItemIdentifier,
    baseVersion: NSFileProviderItemVersion,
    options: NSFileProviderDeleteItemOptions = [],
    request _: NSFileProviderRequest,
    completionHandler: @escaping (Error?) -> Void
  ) -> Progress {
    let progress = Progress(totalUnitCount: -1)
    guard isAccountDomain, let connection else {
      completionHandler(NSFileProviderError(.noSuchItem))
      return progress
    }
    guard !isStoreRebuildInProgress else {
      // The identifier may be one this store has not adopted yet. Answering
      // `noSuchItem` would let the system drop the file, so the delete waits for
      // the re-import (CONF-12).
      completionHandler(NSFileProviderError(.serverUnreachable))
      return progress
    }
    guard let item = ItemIdentifier(hex: identifier.rawValue) else {
      completionHandler(NSFileProviderError(.noSuchItem))
      return progress
    }
    guard !(account?.answersForAnotherStore(item) ?? false) else {
      completionHandler(NSFileProviderError(.serverUnreachable))
      return progress
    }
    let delete = DeleteRequest(
      identifier: item,
      recursive: options.contains(.recursive),
      version: SocketItemVersion(baseVersion: baseVersion),
      connection: connection,
      domainIdentifier: domain.identifier.rawValue,
      completion: DeleteCompletionBox(completionHandler),
      logger: logger
    )
    DispatchQueue.global(qos: .userInitiated).async {
      performDelete(delete)
    }
    return progress
  }

}
