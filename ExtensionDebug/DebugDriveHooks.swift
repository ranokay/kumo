@preconcurrency import FileProvider
import Foundation
import KumoLogic
import UniformTypeIdentifiers

/// Kumo Dev's debug Drive. This file is only compiled into the dev extension;
/// release Kumo links the stub hooks instead.
enum DebugDriveHooks {
  static let domainIdentifier = NSFileProviderDomainIdentifier(KumoDev.driveIdentifier)
  static let answerIdentifier = NSFileProviderItemIdentifier("answer")

  static func item(
    for identifier: NSFileProviderItemIdentifier,
    in domain: NSFileProviderDomain,
    variant: Variant?,
    logger: KumoLogger
  ) -> Result<any NSFileProviderItem, any Error>? {
    guard domain.identifier == domainIdentifier, identifier == answerIdentifier,
      let variant
    else {
      return nil
    }
    logger.info("extension received an item lookup", .identifier(identifier.rawValue))
    return .success(DebugDriveItem.answer(answer(variant: variant, logger: logger)))
  }

  static func contents(
    for identifier: NSFileProviderItemIdentifier,
    in domain: NSFileProviderDomain,
    variant: Variant?,
    logger: KumoLogger
  ) -> Result<(URL, any NSFileProviderItem), any Error>? {
    guard domain.identifier == domainIdentifier, identifier == answerIdentifier,
      let variant
    else {
      return nil
    }

    logger.info("extension received a contents request", .identifier(identifier.rawValue))
    let answer = answer(variant: variant, logger: logger)
    guard case .answered(let text) = answer else {
      return .failure(NSFileProviderError(.serverUnreachable))
    }
    guard let manager = NSFileProviderManager(for: domain) else {
      return .failure(NSFileProviderError(.serverUnreachable))
    }
    do {
      let url = try manager.temporaryDirectoryURL()
        .appendingPathComponent(UUID().uuidString)
      try Data(text.utf8).write(to: url)
      return .success((url, DebugDriveItem.answer(answer)))
    } catch {
      return .failure(error)
    }
  }

  static func enumerator(
    in domain: NSFileProviderDomain,
    variant: Variant?,
    logger: KumoLogger
  ) -> (any NSFileProviderEnumerator)? {
    guard domain.identifier == domainIdentifier, let variant else { return nil }
    return DebugDriveEnumerator(variant: variant, logger: logger)
  }

  static func answer(variant: Variant, logger: KumoLogger) -> DebugDriveAnswer {
    if let cached = DebugDriveCache.shared.answer { return cached }
    let answer = DebugDriveExchange(variant: variant, logger: logger).fetch()
    // Only an answer from the app is cached; a failed exchange is retried on
    // the next lookup.
    if case .answered = answer {
      DebugDriveCache.shared.answer = answer
    }
    return answer
  }
}

final class DebugDriveItem: NSObject, NSFileProviderItem {
  var itemIdentifier: NSFileProviderItemIdentifier = .rootContainer
  var parentItemIdentifier: NSFileProviderItemIdentifier = .rootContainer
  var filename = ""
  var contentType: UTType = .data
  var documentSize: NSNumber?
  var capabilities: NSFileProviderItemCapabilities = []
  var contentVersion = Data("1".utf8)

  var itemVersion: NSFileProviderItemVersion {
    NSFileProviderItemVersion(
      contentVersion: contentVersion,
      metadataVersion: Data("1".utf8)
    )
  }

  override init() {
    super.init()
  }
}

extension DebugDriveItem {
  static func answer(_ answer: DebugDriveAnswer) -> DebugDriveItem {
    let text = answer.text ?? "Kumo app unreachable"
    let item = DebugDriveItem()
    item.itemIdentifier = DebugDriveHooks.answerIdentifier
    item.filename = answer.filename
    item.contentType = .plainText
    item.documentSize = NSNumber(value: text.utf8.count)
    item.capabilities = [.allowsReading]
    item.contentVersion = Data(text.utf8)
    return item
  }
}

enum DebugDriveAnswer: Equatable {
  case answered(text: String)
  case unreachable(reason: String)

  var text: String? {
    if case .answered(let text) = self { return text }
    return nil
  }

  /// The item's name comes from the answer decoded off the socket. The
  /// failure name is deliberately distinct.
  var filename: String {
    switch self {
    case .answered(let text):
      let cleaned = Self.clean(text)
      return cleaned.isEmpty ? "Kumo answered.txt" : "\(cleaned).txt"
    case .unreachable:
      return "Kumo app unreachable.txt"
    }
  }

  private static func clean(_ text: String) -> String {
    let stripped =
      text
      .replacingOccurrences(of: "/", with: "-")
      .replacingOccurrences(of: ":", with: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return String(stripped.prefix(180))
  }
}

struct DebugDriveExchange {
  let variant: Variant
  let logger: KumoLogger

  func fetch() -> DebugDriveAnswer {
    let id = UUID()
    let pid = ProcessInfo.processInfo.processIdentifier
    let receipts = ContainerReceipts(directoryURL: variant.containerCheckURL)
    writeRequestReceipt(id: id, pid: pid, receipts: receipts)

    do {
      return handle(try exchange(id: id, pid: pid), pid: pid, receipts: receipts)
    } catch {
      logger.error(
        "extension socket failed",
        .identifier(id.uuidString),
        .error(error)
      )
      return .unreachable(reason: String(describing: error))
    }
  }

  private func writeRequestReceipt(id: UUID, pid: Int32, receipts: ContainerReceipts) {
    if let url = try? receipts.write(
      "pid \(pid) sent request \(id.uuidString)", name: "request")
    {
      logger.info("extension wrote its request receipt", .path(url.path))
    }
  }

  private func exchange(id: UUID, pid: Int32) throws -> SocketAnswer {
    try ExtensionSocketClient(path: variant.socketURL).exchange(
      .appDescription(id: id),
      connected: {
        logger.info(
          "extension connected to the socket",
          .path(variant.socketURL.path),
          .identifier(id.uuidString)
        )
      },
      sent: {
        logger.info("extension sent its request", .identifier(id.uuidString))
      },
      progress: { _ in
        logger.info("extension received progress", .identifier(id.uuidString))
      }
    )
  }

  private func handle(
    _ answer: SocketAnswer,
    pid: Int32,
    receipts: ContainerReceipts
  ) -> DebugDriveAnswer {
    switch answer {
    case .appDescription(let answerID, let text):
      logger.info("extension received its answer", .identifier(answerID.uuidString), .answer(text))
      readAnswerReceipt(pid: pid, receipts: receipts)
      return .answered(text: text)
    case .contents(let answerID, _, _):
      logger.info("extension received contents", .identifier(answerID.uuidString))
      return .unreachable(reason: "the debug Drive does not download")
    case .partialContents(let answerID, _, _, _, _):
      logger.info("extension received a streamed range", .identifier(answerID.uuidString))
      return .unreachable(reason: "the debug Drive does not stream")
    case .thumbnails(let answerID, let images):
      logger.info(
        "extension received thumbnails",
        .identifier(answerID.uuidString),
        .count(images.count)
      )
      return .unreachable(reason: "the debug Drive has no images")
    case .cancelled(let answerID):
      logger.info("extension received a cancelled answer", .identifier(answerID.uuidString))
      return .unreachable(reason: "cancelled")
    case .failure(let answerID, let reason):
      logger.error(
        "extension received a failure",
        .identifier(answerID.uuidString),
        .error(domain: "socket", code: 0, description: reason)
      )
      return .unreachable(reason: reason)
    case .creationBegun(let answerID, let item):
      logger.info(
        "extension received a creation identifier",
        .identifier(answerID.uuidString),
        .identifier(item)
      )
      return .unreachable(reason: "the debug Drive does not upload")
    case .reimported(let answerID, _, _):
      logger.info(
        "extension received a re-import answer", .identifier(answerID.uuidString))
      return .unreachable(reason: "the debug Drive does not re-import")
    case .uploaded(let answerID, let item):
      logger.info(
        "extension received an uploaded item",
        .identifier(answerID.uuidString),
        .identifier(item.identifier)
      )
      return .unreachable(reason: "the debug Drive does not upload")
    case .uploadFailure(let answerID, let reason, let code):
      logger.error(
        "extension received an upload failure",
        .identifier(answerID.uuidString),
        .answer(code.rawValue),
        .error(domain: "socket", code: 0, description: reason)
      )
      return .unreachable(reason: reason)
    case .modified(let answerID, let item):
      logger.info(
        "extension received a modified item",
        .identifier(answerID.uuidString),
        .identifier(item.identifier)
      )
      return .unreachable(reason: "the debug Drive does not change items")
    case .deleted(let answerID):
      logger.info("extension received a deleted item", .identifier(answerID.uuidString))
      return .unreachable(reason: "the debug Drive does not delete items")
    case .collision(let answerID, let item), .deletionRejected(let answerID, let item):
      logger.info(
        "extension received a collision or refused delete",
        .identifier(answerID.uuidString),
        .identifier(item.identifier)
      )
      return .unreachable(reason: "the debug Drive does not create or delete items")
    }
  }

  private func readAnswerReceipt(pid: Int32, receipts: ContainerReceipts) {
    if let receipt = try? receipts.read(name: "answer") {
      logger.info(
        "extension read its answer receipt",
        .path(receipts.url(forName: "answer").path),
        .answer(receipt)
      )
    } else {
      logger.error(
        "extension could not read its answer receipt",
        .path(receipts.url(forName: "answer").path)
      )
    }
  }
}

final class DebugDriveCache: @unchecked Sendable {
  static let shared = DebugDriveCache()

  private let lock = NSLock()
  private var stored: DebugDriveAnswer?

  var answer: DebugDriveAnswer? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }
    set {
      lock.lock()
      stored = newValue
      lock.unlock()
    }
  }
}

final class DebugDriveEnumerator: NSObject, NSFileProviderEnumerator {
  private let variant: Variant
  private let logger: KumoLogger

  init(variant: Variant, logger: KumoLogger) {
    self.variant = variant
    self.logger = logger
  }

  func invalidate() {}

  func enumerateItems(
    for observer: NSFileProviderEnumerationObserver,
    startingAt page: NSFileProviderPage
  ) {
    logger.info("extension enumerated its debug items")
    let answer = DebugDriveHooks.answer(variant: variant, logger: logger)
    observer.didEnumerate([DebugDriveItem.answer(answer)])
    observer.finishEnumerating(upTo: nil)
  }

  func enumerateChanges(
    for observer: NSFileProviderChangeObserver,
    from anchor: NSFileProviderSyncAnchor
  ) {
    logger.info("extension enumerated debug changes")
    // A signal means the app's answer may have changed; ask it again.
    DebugDriveCache.shared.answer = nil
    let answer = DebugDriveHooks.answer(variant: variant, logger: logger)
    observer.didUpdate([DebugDriveItem.answer(answer)])
    observer.finishEnumeratingChanges(
      upTo: NSFileProviderSyncAnchor(Data("debug".utf8)),
      moreComing: false
    )
  }

  func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
    completionHandler(NSFileProviderSyncAnchor(Data("debug".utf8)))
  }
}
