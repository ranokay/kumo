@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// Forwards one `fetchContents` to the app and hands back what it staged.
extension KumoFileProviderExtension {
  func forwardContents(
    row: StoredItem,
    item: ItemIdentifier,
    connection: AppConnection,
    completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
  ) -> Progress {
    let callID = UUID()
    let progress = Progress(totalUnitCount: row.size ?? -1)
    let progressBox = ProgressBox(progress)
    let completion = FetchCompletionBox(completionHandler)
    let domainIdentifier = domain.identifier.rawValue
    let logger = self.logger
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let contents = try connection.fetchContents(
          id: callID,
          domain: domainIdentifier,
          item: item.hex
        ) { transferred, total in
          if total > 0 {
            progressBox.progress.totalUnitCount = total
          }
          progressBox.progress.completedUnitCount = transferred
        }
        let handle = MegaHandle(hex: contents.handle)
        // When the app fetched the row's own node, the system already holds the
        // version the row presents. Reporting that node as a new content version
        // would look like a remote change and fetch the file again, which is
        // what a package's copy would do for every unchanged attachment
        // (ADR-0005, CONF-9). Only a download of another node advances it.
        let presented = ItemPresentation.present(
          row, contentVersion: handle == row.handle ? nil : handle)
        completion.call(contents.path, FileProviderItem(presented), nil)
      } catch AppConnection.Failure.cancelled {
        let cancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        logger.info(
          "fetchContents ended cancelled",
          .identifier(callID.uuidString),
          .error(cancelled)
        )
        completion.call(nil, nil, cancelled)
      } catch AppConnection.Failure.fetchFailed(let reason) {
        // The reading app shows an error's localized description and failure
        // reason. Kumo's own text travels in both, so the alert can name why
        // the file did not download (UPLOAD-6, #25).
        let text = reason ?? "Kumo could not download the file."
        let failure = NSError(
          domain: NSFileProviderErrorDomain,
          code: NSFileProviderError.serverUnreachable.rawValue,
          userInfo: [
            NSLocalizedDescriptionKey: text,
            NSLocalizedFailureReasonErrorKey: text,
          ]
        )
        logger.error(
          "fetchContents failed",
          .identifier(item.hex),
          .error(failure)
        )
        completion.call(nil, nil, failure)
      } catch {
        logger.error(
          "fetchContents failed",
          .identifier(item.hex),
          .error(error)
        )
        completion.call(nil, nil, NSFileProviderError(.serverUnreachable))
      }
    }
    progress.cancellationHandler = {
      DispatchQueue.global(qos: .userInitiated).async {
        connection.cancel(id: callID, domain: domainIdentifier, item: item.hex)
      }
    }
    return progress
  }
}

/// `Progress` is thread-safe but not marked Sendable, so the detached fetch
/// carries it in this box.
nonisolated final class ProgressBox: @unchecked Sendable {
  let progress: Progress

  init(_ progress: Progress) {
    self.progress = progress
  }
}

/// The File Provider completion handler may run on any queue, and its type is
/// not Sendable, so the fetch carries it in this box.
nonisolated final class FetchCompletionBox: @unchecked Sendable {
  private let store: (URL?, NSFileProviderItem?, (any Error)?) -> Void

  init(_ store: @escaping (URL?, NSFileProviderItem?, (any Error)?) -> Void) {
    self.store = store
  }

  func call(_ url: URL?, _ item: NSFileProviderItem?, _ error: (any Error)?) {
    store(url, item, error)
  }
}
