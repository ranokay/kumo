import Foundation
import KumoLogic

/// The app's side of the app-group socket. One request per connection; the
/// handler may stream progress messages before it answers.
final class AnswerServer: @unchecked Sendable {
  typealias Handler =
    @Sendable (SocketRequest, @escaping @Sendable (SocketMessage) -> Void) async -> [SocketMessage]

  let socketURL: URL

  private let server: ExtensionSocketServer

  init(
    variant: Variant,
    logger: KumoLogger,
    handler: @escaping Handler
  ) throws {
    socketURL = variant.socketURL
    server = try Self.makeServer(variant: variant, logger: logger, handler: handler)
    server.start()
  }

  private static func makeServer(
    variant: Variant,
    logger: KumoLogger,
    handler: @escaping Handler
  ) throws -> ExtensionSocketServer {
    try ExtensionSocketServer(
      path: variant.socketURL,
      handler: { message, send in
        guard case .request(let request) = message else { return [] }
        logger.info(
          "app received socket request",
          .answer(request.commandName),
          .identifier(request.requestID.uuidString)
        )
        // Progress written through `send` never reaches `sent`, so log it here:
        // it is the receipt that Finder's progress follows the byte counts.
        let logged: @Sendable (SocketMessage) -> Void = { value in
          logSent(value, logger: logger)
          send(value)
        }
        let box = ReplyBox()
        let semaphore = DispatchSemaphore(value: 0)
        Task {
          box.store(await handler(request, logged))
          semaphore.signal()
        }
        semaphore.wait()
        return box.take() ?? []
      },
      sent: { message in
        logSent(message, logger: logger)
      }
    )
  }

  nonisolated private static func logSent(_ message: SocketMessage, logger: KumoLogger) {
    switch message {
    case .progress(let progress):
      logProgress(progress, logger: logger)
    case .answer(let answer):
      logAnswer(answer, logger: logger)
    case .request:
      break
    }
  }

  nonisolated private static func logProgress(
    _ progress: SocketProgress,
    logger: KumoLogger
  ) {
    switch progress {
    case .started(let id):
      logger.info("app sent started", .identifier(id.uuidString))
    case .download(let id, let transferred, let total):
      logger.info(
        "app sent download progress",
        .identifier(id.uuidString),
        .count(Int(transferred)),
        .count(Int(total))
      )
    case .upload(let id, let transferred, let total):
      logger.info(
        "app sent upload progress",
        .identifier(id.uuidString),
        .count(Int(transferred)),
        .count(Int(total))
      )
    }
  }

  nonisolated private static func logAnswer(_ answer: SocketAnswer, logger: KumoLogger) {
    switch answer {
    case .appDescription, .contents, .cancelled, .thumbnails, .failure:
      logValueAnswer(answer, logger: logger)
    case .creationBegun, .uploaded, .modified, .deleted, .uploadFailure:
      logItemAnswer(answer, logger: logger)
    }
  }

  nonisolated private static func logValueAnswer(
    _ answer: SocketAnswer,
    logger: KumoLogger
  ) {
    switch answer {
    case .appDescription(let id, let text):
      logger.info("app sent answer", .identifier(id.uuidString), .answer(text))
    case .contents(let id, let path, let handle):
      logger.info(
        "app sent contents",
        .identifier(id.uuidString),
        .path(path),
        .identifier(handle)
      )
    case .cancelled(let id):
      logger.info("app sent cancelled", .identifier(id.uuidString))
    case .thumbnails(let id, let images):
      logger.info(
        "app sent thumbnails",
        .identifier(id.uuidString),
        .count(images.count),
        .count(images.compactMap(\.data).reduce(0) { $0 + $1.count })
      )
    case .failure(let id, let reason):
      logger.info(
        "app sent failure",
        .identifier(id.uuidString),
        .error(domain: "socket", code: 0, description: reason)
      )
    default:
      break
    }
  }

  nonisolated private static func logItemAnswer(
    _ answer: SocketAnswer,
    logger: KumoLogger
  ) {
    switch answer {
    case .creationBegun(let id, let item):
      logger.info(
        "app sent creation begun",
        .identifier(id.uuidString),
        .identifier(item)
      )
    case .uploaded(let id, let item):
      logger.info(
        "app sent uploaded item",
        .identifier(id.uuidString),
        .identifier(item.identifier),
        .identifier(item.handle)
      )
    case .modified(let id, let item):
      logger.info(
        "app sent modified item",
        .identifier(id.uuidString),
        .identifier(item.identifier),
        .identifier(item.handle)
      )
    case .deleted(let id):
      logger.info("app sent deleted item", .identifier(id.uuidString))
    case .uploadFailure(let id, let reason, let code):
      logger.info(
        "app sent upload failure",
        .identifier(id.uuidString),
        .answer(code.rawValue),
        .error(domain: "socket", code: 0, description: reason)
      )
    default:
      break
    }
  }
}

nonisolated private final class ReplyBox: @unchecked Sendable {
  private let lock = NSLock()
  private var replies: [SocketMessage]?

  func store(_ replies: [SocketMessage]) {
    lock.lock()
    self.replies = replies
    lock.unlock()
  }

  func take() -> [SocketMessage]? {
    lock.lock()
    defer { lock.unlock() }
    return replies
  }
}
