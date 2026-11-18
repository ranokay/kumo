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
    // The system asks for one content version so extents of two versions never
    // meet in one file (`NSFileProviderReplicatedExtension.h:1225-1227`). With
    // `.strictVersioning` a store that no longer holds it must say so before
    // any bytes are cloned; otherwise the current version may be served and
    // the system handles it as a remote update (`:1298-1302`).
    let presented = ItemPresentation.present(row)
    if options.contains(.strictVersioning), let requestedVersion,
      requestedVersion.contentVersion != presented.contentVersion
    {
      let refusal = Self.refusal(
        requested: requestedVersion,
        presented: presented,
        item: item,
        message: "fetchPartialContents refused another version",
        logger: logger
      )
      completionHandler(nil, nil, NSRange(), [], refusal)
      return Progress()
    }
    return forwardPartialContents(
      PartialCall(
        row: row,
        item: item,
        version: requestedVersion,
        options: options,
        connection: connection,
        range: minimalRange,
        alignment: alignment
      ),
      completionHandler: completionHandler
    )
  }
}

/// One forwarded partial call, so the async answer keeps its context without
/// a long parameter list.
struct PartialCall {
  let row: StoredItem
  let item: ItemIdentifier
  let version: NSFileProviderItemVersion?
  let options: NSFileProviderFetchContentsOptions
  let connection: AppConnection
  let range: NSRange
  let alignment: Int
}

extension KumoFileProviderExtension {
  func forwardPartialContents(
    _ call: PartialCall,
    completionHandler:
      @escaping (
        URL?, (any NSFileProviderItem)?, NSRange, NSFileProviderMaterializationFlags,
        (any Error)?
      ) -> Void
  ) -> Progress {
    let callID = UUID()
    let progress = Progress(totalUnitCount: Int64(max(call.range.length, 1)))
    let completion = PartialCompletionBox(completionHandler)
    let domainIdentifier = domain.identifier.rawValue
    let logger = self.logger
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let contents = try call.connection.fetchPartialContents(
          id: callID,
          domain: domainIdentifier,
          item: call.item.hex,
          offset: Int64(call.range.location),
          length: Int64(call.range.length),
          alignment: Int64(call.alignment)
        )
        Self.answer(call: call, contents: contents, completion: completion, logger: logger)
      } catch AppConnection.Failure.cancelled {
        let cancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        completion.call(nil, nil, NSRange(), [], cancelled)
      } catch AppConnection.Failure.fetchFailed(let reason) {
        completion.call(
          nil, nil, NSRange(), [],
          Self.streamFailure(reason, item: call.item, logger: logger))
      } catch {
        logger.error(
          "fetchPartialContents failed", .identifier(call.item.hex), .error(error))
        completion.call(nil, nil, NSRange(), [], NSFileProviderError(.serverUnreachable))
      }
    }
    progress.cancellationHandler = {
      DispatchQueue.global(qos: .userInitiated).async {
        call.connection.cancelPartial(
          id: callID, domain: domainIdentifier, item: call.item.hex)
      }
    }
    return progress
  }

  /// The answer for the app's clone: the requested version while it matches,
  /// the current one otherwise unless `.strictVersioning` asks to refuse.
  private static func answer(
    call: PartialCall,
    contents: PartialContentsAnswer,
    completion: PartialCompletionBox,
    logger: KumoLogger
  ) {
    let handle = MegaHandle(hex: contents.handle)
    // As with a whole fetch, only a stream of another node advances the
    // content version the system holds (CONF-9).
    let presented = ItemPresentation.present(
      call.row, contentVersion: handle == call.row.handle ? nil : handle)
    // The app can stream another node between the check in the caller and this
    // answer, so the presented content version can differ. With
    // `.strictVersioning` the clone is dropped and the version reported;
    // otherwise the answer carries the current version, which the system
    // handles as a remote update (`NSFileProviderReplicatedExtension.h:1298-1302`).
    let presentsRequestedVersion =
      call.version.map { $0.contentVersion == presented.contentVersion } ?? true
    if !presentsRequestedVersion, call.options.contains(.strictVersioning) {
      let refusal = refusal(
        requested: call.version,
        presented: presented,
        item: call.item,
        message: "fetchPartialContents refused the streamed node's version",
        logger: logger
      )
      do {
        try FileManager.default.removeItem(at: contents.path)
      } catch {
        logger.info(
          "could not drop a refused clone", .identifier(call.item.hex), .error(error))
      }
      completion.call(nil, nil, NSRange(), [], refusal)
      return
    }
    let answered: LogMessage =
      presentsRequestedVersion
      ? "fetchPartialContents answered"
      : "fetchPartialContents answered the current version"
    logger.info(
      answered,
      .identifier(call.item.hex),
      .count(Int(contents.offset)),
      .count(Int(contents.length)),
      .answer(describeVersion(call.version)),
      .answer(describeItem(presented))
    )
    completion.call(
      contents.path,
      FileProviderItem(presented, version: presentsRequestedVersion ? call.version : nil),
      NSRange(location: Int(contents.offset), length: Int(contents.length)),
      [],
      nil
    )
  }

  /// The error a strict partial answer returns when the app cannot serve the
  /// content version the system asked for (`NSFileProviderReplicatedExtension.h:1298-1302`).
  /// Logs both versions so successive answers can be compared in the run log.
  private static func refusal(
    requested: NSFileProviderItemVersion?,
    presented: FinderItemValue,
    item: ItemIdentifier,
    message: LogMessage,
    logger: KumoLogger
  ) -> NSFileProviderError {
    logger.info(
      message,
      .identifier(item.hex),
      .answer(describeVersion(requested)),
      .answer(describeItem(presented))
    )
    return NSFileProviderError(.versionNoLongerAvailable)
  }

  /// A version in a few hex characters, for the run log.
  private static func describeVersion(_ version: NSFileProviderItemVersion?) -> String {
    guard let version else { return "version none" }
    return "version \(hex(version.contentVersion))/\(hex(version.metadataVersion))"
  }

  private static func describeItem(_ item: FinderItemValue) -> String {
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
