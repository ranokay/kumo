@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// One image per item, as File Provider hands it to the system.
typealias ThumbnailHandler = (NSFileProviderItemIdentifier, Data?, Error?) -> Void

/// Forwards one `fetchThumbnails` call to the app and hands its images back.
///
/// The store is read here, so an identifier Kumo can't find is answered
/// `noSuchItem` and never becomes the system's final "no image" answer, which
/// Finder would keep for the item's content version (ADR-0017). The app answers
/// MEGA's bytes as stored, or no image for a file MEGA has none for.
extension KumoFileProviderExtension {
  /// Finder asks for one image per item and content version, always at
  /// 2048 x 2048, and draws it at every size (`docs/research/fp-thumbnails.md`).
  /// Kumo returns MEGA's preview whatever the size, and the thumbnail only when
  /// there is no preview (ADR-0017).
  func fetchThumbnails(
    for itemIdentifiers: [NSFileProviderItemIdentifier],
    requestedSize _: CGSize,
    perThumbnailCompletionHandler: @escaping ThumbnailHandler,
    completionHandler: @escaping (Error?) -> Void
  ) -> Progress {
    let progress = Progress(totalUnitCount: Int64(itemIdentifiers.count))
    guard isAccountDomain else {
      // The debug Drive has no MEGA images.
      for identifier in itemIdentifiers {
        perThumbnailCompletionHandler(identifier, nil, nil)
      }
      progress.completedUnitCount = progress.totalUnitCount
      completionHandler(nil)
      return progress
    }
    guard let account, let connection else {
      // Without the store or the app group Kumo can't tell whether a file has
      // an image. A nil answer would be final for the content version, so the
      // item keeps a retryable error (ADR-0017).
      for identifier in itemIdentifiers {
        perThumbnailCompletionHandler(identifier, nil, NSFileProviderError(.serverUnreachable))
      }
      progress.completedUnitCount = progress.totalUnitCount
      completionHandler(nil)
      return progress
    }
    // A rebuilt store cannot tell an image's item from one it never held, and a
    // final "no image" would stick, so the call waits for the re-import
    // (CONF-12).
    let fromAnotherStore = itemIdentifiers.contains { identifier in
      guard let item = ItemIdentifier(hex: identifier.rawValue) else { return false }
      return account.answersForAnotherStore(item)
    }
    guard !isStoreRebuildInProgress, !fromAnotherStore else {
      for identifier in itemIdentifiers {
        perThumbnailCompletionHandler(identifier, nil, NSFileProviderError(.serverUnreachable))
      }
      progress.completedUnitCount = progress.totalUnitCount
      completionHandler(nil)
      return progress
    }

    let call = ThumbnailCall(
      identifiers: itemIdentifiers,
      account: account,
      connection: connection,
      domainIdentifier: domain.identifier.rawValue,
      logger: logger,
      progress: progress,
      completion: ThumbnailCompletionBox(
        perThumbnail: perThumbnailCompletionHandler,
        completion: completionHandler
      )
    )
    logger.info("extension asked the app for thumbnails", .count(itemIdentifiers.count))
    DispatchQueue.global(qos: .userInitiated).async { call.run() }
    // The call holds the Progress, so the handler captures it weakly: otherwise
    // every call leaks its completion handlers for the life of the Progress.
    progress.cancellationHandler = { [weak call] in call?.cancel() }
    return progress
  }
}

/// One `fetchThumbnails` call's work: split the identifiers the store knows from
/// those it doesn't, ask the app for the rest, then answer each item.
private final class ThumbnailCall: @unchecked Sendable {
  let identifiers: [NSFileProviderItemIdentifier]
  let account: AccountDomain
  let connection: AppConnection
  let domainIdentifier: String
  let logger: KumoLogger
  let progress: Progress
  let completion: ThumbnailCompletionBox
  let callID = UUID()

  init(
    identifiers: [NSFileProviderItemIdentifier],
    account: AccountDomain,
    connection: AppConnection,
    domainIdentifier: String,
    logger: KumoLogger,
    progress: Progress,
    completion: ThumbnailCompletionBox
  ) {
    self.identifiers = identifiers
    self.account = account
    self.connection = connection
    self.domainIdentifier = domainIdentifier
    self.logger = logger
    self.progress = progress
    self.completion = completion
  }

  func run() {
    var wanted: [String] = []
    for identifier in identifiers {
      if let item = fileItem(for: identifier) {
        wanted.append(item)
      }
    }
    guard !wanted.isEmpty else {
      completion.finish(nil)
      return
    }

    do {
      let images = try connection.fetchThumbnails(
        id: callID,
        domain: domainIdentifier,
        items: wanted
      )
      deliver(images, for: wanted)
      completion.finish(nil)
    } catch AppConnection.Failure.cancelled {
      // The cancellation handler already answered the call.
    } catch {
      logger.error("extension thumbnail request failed", .error(error))
      completion.finish(NSFileProviderError(.serverUnreachable))
    }
  }

  /// Ends the call the system cancelled and drops the app's fetches.
  func cancel() {
    let cancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
    guard completion.finish(cancelled) else { return }
    let connection = self.connection
    let callID = self.callID
    let domainIdentifier = self.domainIdentifier
    DispatchQueue.global(qos: .userInitiated).async {
      connection.cancelThumbnails(id: callID, domain: domainIdentifier)
    }
  }

  /// The store's identifier for a file, or a per-item answer for an item it has
  /// no file row for. A store that can't be read is retryable, as it is for
  /// `item(for:)` and `fetchContents`, not the final `noSuchItem`.
  private func fileItem(for identifier: NSFileProviderItemIdentifier) -> String? {
    var failure = NSFileProviderError(.noSuchItem)
    if let item = ItemIdentifier(hex: identifier.rawValue) {
      do {
        if let row = try account.reader.item(item), row.kind == .file {
          return item.hex
        }
      } catch {
        logger.error("extension could not read an item row", .error(error))
        failure = NSFileProviderError(.serverUnreachable)
      }
    }
    completion.deliver(identifier, nil, failure)
    progress.completedUnitCount += 1
    return nil
  }

  private func deliver(_ images: [SocketThumbnail], for items: [String]) {
    var byItem: [String: SocketThumbnail] = [:]
    for image in images {
      byItem[image.item] = image
    }
    var bytes = 0
    for item in items {
      bytes += deliver(byItem[item], for: item)
      progress.completedUnitCount += 1
    }
    logger.info(
      "extension answered thumbnails",
      .identifier(callID.uuidString),
      .count(items.count),
      .count(bytes)
    )
  }

  /// Answers one item and returns the bytes it received.
  private func deliver(_ image: SocketThumbnail?, for item: String) -> Int {
    let identifier = NSFileProviderItemIdentifier(item)
    guard let image else {
      completion.deliver(identifier, nil, NSFileProviderError(.serverUnreachable))
      return 0
    }
    if let failure = image.failure {
      logger.info(
        "extension answered a thumbnail error",
        .identifier(item),
        .error(domain: "thumbnail", code: 0, description: failure)
      )
      completion.deliver(identifier, nil, NSFileProviderError(.serverUnreachable))
      return 0
    }
    completion.deliver(identifier, image.data, nil)
    return image.data?.count ?? 0
  }
}

/// Answers a thumbnail call once. The system's per-item handler and its final
/// handler are called from the socket worker or the cancellation handler, and
/// whichever finishes the call first wins.
nonisolated final class ThumbnailCompletionBox: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false
  private let perThumbnail: (NSFileProviderItemIdentifier, Data?, (any Error)?) -> Void
  private let completion: ((any Error)?) -> Void

  init(
    perThumbnail: @escaping ThumbnailHandler,
    completion: @escaping ((any Error)?) -> Void
  ) {
    self.perThumbnail = perThumbnail
    self.completion = completion
  }

  func deliver(
    _ identifier: NSFileProviderItemIdentifier,
    _ data: Data?,
    _ error: (any Error)?
  ) {
    lock.lock()
    defer { lock.unlock() }
    guard !finished else { return }
    perThumbnail(identifier, data, error)
  }

  /// Ends the call with `error` unless it already ended. Returns true when this
  /// call ended it.
  @discardableResult
  func finish(_ error: (any Error)?) -> Bool {
    lock.lock()
    guard !finished else {
      lock.unlock()
      return false
    }
    finished = true
    lock.unlock()
    completion(error)
    return true
  }
}
