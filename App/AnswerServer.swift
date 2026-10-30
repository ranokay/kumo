import Foundation
import KumoLogic
import os

/// The app's side of the app-group socket. One request per connection; the
/// reply is a progress message and then the answer.
final class AnswerServer: @unchecked Sendable {
  let socketURL: URL

  private let server: ExtensionSocketServer
  private let answerText: String
  private let logger: Logger

  init(
    variant: Variant,
    answerText: String,
    logger: Logger,
    onRequest: (@Sendable () -> Void)? = nil
  ) throws {
    self.socketURL = variant.socketURL
    self.answerText = answerText
    self.logger = logger

    let logger = self.logger
    let answer = self.answerText
    let pid = ProcessInfo.processInfo.processIdentifier

    self.server = try ExtensionSocketServer(
      path: variant.socketURL,
      handler: { message in
        guard case .request(.appDescription(let id)) = message else { return [] }
        logger.info(
          "app received request id=\(id.uuidString, privacy: .public) pid=\(pid, privacy: .public)"
        )
        onRequest?()
        return [.progress(.started(id: id)), .answer(.appDescription(id: id, text: answer))]
      },
      sent: { message in
        switch message {
        case .progress(let progress):
          if case .started(let id) = progress {
            logger.info(
              "app sent progress id=\(id.uuidString, privacy: .public) pid=\(pid, privacy: .public)"
            )
          }
        case .answer(let answer):
          switch answer {
          case .appDescription(let id, let text):
            logger.info(
              "app sent answer id=\(id.uuidString, privacy: .public) text=\(text, privacy: .public) pid=\(pid, privacy: .public)"
            )
          case .failure(let id, let reason):
            logger.info(
              "app sent failure id=\(id.uuidString, privacy: .public) reason=\(reason, privacy: .public) pid=\(pid, privacy: .public)"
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
