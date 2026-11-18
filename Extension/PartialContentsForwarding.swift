@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// Forwards one partial read to the app, which answers from the file's
/// read-ahead with a clone of its streamed cache and the range to take. The
/// system clones and unlinks the URL it is given
/// (`NSFileProviderReplicatedExtension.h:1260`), so the app's cache keeps its
/// bytes for the next call (ADR-0018).
extension KumoFileProviderExtension {
  func fetchPartialContents(
    for itemIdentifier: NSFileProviderItemIdentifier,
    version requestedVersion: NSFileProviderItemVersion?,
    request: NSFileProviderRequest,
    minimalRange: NSRange,
    aligningTo alignment: Int,
    options: NSFileProviderFetchContentsOptions,
    completionHandler:
      @escaping (
        URL?, (any NSFileProviderItem)?, NSRange, NSFileProviderMaterializationFlags,
        (any Error)?
      ) -> Void
  ) -> Progress {
    guard isAccountDomain, let account, let connection else {
      completionHandler(nil, nil, NSRange(), [], NSFileProviderError(.noSuchItem))
      return Progress()
    }
    guard !isStoreRebuildInProgress else {
      completionHandler(nil, nil, NSRange(), [], NSFileProviderError(.serverUnreachable))
      return Progress()
    }
    guard let item = ItemIdentifier(hex: itemIdentifier.rawValue) else {
      completionHandler(nil, nil, NSRange(), [], NSFileProviderError(.noSuchItem))
      return Progress()
    }
    guard !account.answersForAnotherStore(item) else {
      completionHandler(nil, nil, NSRange(), [], NSFileProviderError(.serverUnreachable))
      return Progress()
    }
    let row: StoredItem
    do {
      // A row the store cannot see for a moment (the feed re-keying a new
      // file) is retryable; deleting the item would drop what the reader
      // already has.
      guard let found = try account.reader.item(item) else {
        completionHandler(nil, nil, NSRange(), [], NSFileProviderError(.serverUnreachable))
        return Progress()
      }
      guard found.kind == .file else {
        completionHandler(nil, nil, NSRange(), [], NSFileProviderError(.noSuchItem))
        return Progress()
      }
      row = found
    } catch {
      logger.error("extension could not read an item row", .error(error))
      completionHandler(nil, nil, NSRange(), [], NSFileProviderError(.serverUnreachable))
      return Progress()
    }
    return forwardPartialContents(
      row: row,
      item: item,
      version: requestedVersion,
      connection: connection,
      minimalRange: minimalRange,
      alignment: alignment,
      completionHandler: completionHandler
    )
  }
}

extension KumoFileProviderExtension {
  func forwardPartialContents(
    row: StoredItem,
    item: ItemIdentifier,
    version: NSFileProviderItemVersion?,
    connection: AppConnection,
    minimalRange: NSRange,
    alignment: Int,
    completionHandler:
      @escaping (
        URL?, (any NSFileProviderItem)?, NSRange, NSFileProviderMaterializationFlags,
        (any Error)?
      ) -> Void
  ) -> Progress {
    let callID = UUID()
    let progress = Progress(totalUnitCount: Int64(max(minimalRange.length, 1)))
    let completion = PartialCompletionBox(completionHandler)
    let domainIdentifier = domain.identifier.rawValue
    let logger = self.logger
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let contents = try connection.fetchPartialContents(
          id: callID,
          domain: domainIdentifier,
          item: item.hex,
          offset: Int64(minimalRange.location),
          length: Int64(minimalRange.length),
          alignment: Int64(alignment)
        )
        let handle = MegaHandle(hex: contents.handle)
        // As with a whole fetch, only a stream of another node advances the
        // content version the system holds (CONF-9).
        let presented = ItemPresentation.present(
          row, contentVersion: handle == row.handle ? nil : handle)
        logger.info(
          "fetchPartialContents answered",
          .identifier(item.hex),
          .count(Int(contents.offset)),
          .count(Int(contents.length)),
          .answer(Self.describe(version)),
          .answer(Self.describe(presented))
        )
        // The answer carries the version the system asked for. If the store
        // no longer holds its content, the system must learn that rather than
        // see the item as remotely changed (`NSFileProviderReplicatedExtension.h`).
        if let version, version.contentVersion != presented.contentVersion {
          logger.info(
            "fetchPartialContents refused another version",
            .identifier(item.hex),
            .answer(Self.describe(version))
          )
          completion.call(
            nil, nil, NSRange(), [], NSFileProviderError(.versionNoLongerAvailable))
          return
        }
        completion.call(
          contents.path,
          FileProviderItem(presented, version: version),
          NSRange(location: Int(contents.offset), length: Int(contents.length)),
          [],
          nil
        )
      } catch AppConnection.Failure.cancelled {
        let cancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        completion.call(nil, nil, NSRange(), [], cancelled)
      } catch AppConnection.Failure.fetchFailed(let reason) {
        completion.call(
          nil, nil, NSRange(), [], Self.streamFailure(reason, item: item, logger: logger))
      } catch {
        logger.error(
          "fetchPartialContents failed",
          .identifier(item.hex),
          .error(error)
        )
        completion.call(
          nil, nil, NSRange(), [], NSFileProviderError(.serverUnreachable))
      }
    }
    progress.cancellationHandler = {
      DispatchQueue.global(qos: .userInitiated).async {
        connection.cancelPartial(id: callID, domain: domainIdentifier, item: item.hex)
      }
    }
    return progress
  }

  /// A version or item in a few hex characters, for the run log.
  static func describe(_ version: NSFileProviderItemVersion?) -> String {
    guard let version else { return "version none" }
    return "version \(hex(version.contentVersion))/\(hex(version.metadataVersion))"
  }

  static func describe(_ item: FinderItemValue) -> String {
    "presented \(item.identifier) \(hex(item.contentVersion))/\(hex(item.metadataVersion)) "
      + "size \(item.documentSize.map(String.init) ?? "nil") kind \(item.kind)"
  }

  private static func hex(_ data: Data) -> String {
    let prefix = data.prefix(8).map { String(format: "%02x", $0) }.joined()
    return data.count > 8 ? prefix + "…" : prefix
  }

  private static func streamFailure(
    _ reason: String?,
    item: ItemIdentifier,
    logger: KumoLogger
  ) -> NSError {
    let text = reason ?? "Kumo could not stream part of the file."
    let failure = NSError(
      domain: NSFileProviderErrorDomain,
      code: NSFileProviderError.serverUnreachable.rawValue,
      userInfo: [
        NSLocalizedDescriptionKey: text,
        NSLocalizedFailureReasonErrorKey: text,
      ]
    )
    logger.error(
      "fetchPartialContents failed",
      .identifier(item.hex),
      .error(failure)
    )
    return failure
  }
}

/// The partial completion handler runs on any queue and its types are not
/// Sendable, so the fetch carries it in this box.
nonisolated final class PartialCompletionBox: @unchecked Sendable {
  private let store:
    (URL?, (any NSFileProviderItem)?, NSRange, NSFileProviderMaterializationFlags, (any Error)?) ->
      Void

  init(
    _ store:
      @escaping (
        URL?, (any NSFileProviderItem)?, NSRange, NSFileProviderMaterializationFlags,
        (any Error)?
      ) -> Void
  ) {
    self.store = store
  }

  func call(
    _ url: URL?,
    _ item: (any NSFileProviderItem)?,
    _ range: NSRange,
    _ flags: NSFileProviderMaterializationFlags,
    _ error: (any Error)?
  ) {
    store(url, item, range, flags, error)
  }
}
