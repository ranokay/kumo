import Foundation
import KumoLogic

/// The app's side of the app-group socket. One request per connection; the
/// reply is a progress message and then the answer.
final class AnswerServer: @unchecked Sendable {
  let socketURL: URL

  private let server: ExtensionSocketServer
  private let answerText: String
  private let logger: KumoLogger

  init(
    variant: Variant,
    answerText: String,
    logger: KumoLogger,
    onRequest: (@Sendable () -> Void)? = nil
  ) throws {
    self.socketURL = variant.socketURL
    self.answerText = answerText
    self.logger = logger

    let logger = self.logger
    let answer = self.answerText

    self.server = try ExtensionSocketServer(
      path: variant.socketURL,
      handler: { message in
        guard case .request(.appDescription(let id)) = message else { return [] }
        logger.info("app received request", .identifier(id.uuidString))
        onRequest?()
        return [.progress(.started(id: id)), .answer(.appDescription(id: id, text: answer))]
      },
      sent: { message in
        switch message {
        case .progress(let progress):
          if case .started(let id) = progress {
            logger.info("app sent progress", .identifier(id.uuidString))
          }
        case .answer(let answer):
          switch answer {
          case .appDescription(let id, let text):
            logger.info("app sent answer", .identifier(id.uuidString), .answer(text))
          case .failure(let id, let reason):
            logger.info(
              "app sent failure",
              .identifier(id.uuidString),
              .error(domain: "socket", code: 0, description: reason)
            )
          }
        case .request:
          break
        }
      }
    )
    server.start()
  }
}
