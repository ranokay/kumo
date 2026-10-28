import Foundation
import KumoLogic
import os

/// The app's side of the app-group socket. One request per connection; the
/// reply is a progress message and then the answer.
final class AnswerServer: @unchecked Sendable {
  let socketURL: URL

  private let server: UnixSocketServer
  private let receipts: ContainerReceipts
  private let answerText: String
  private let logger: Logger

  init(variant: Variant, answerText: String, logger: Logger) throws {
    self.socketURL = variant.socketURL
    self.receipts = ContainerReceipts(directoryURL: variant.containerCheckURL)
    self.answerText = answerText
    self.logger = logger

    let receipts = self.receipts
    let logger = self.logger
    let answer = self.answerText
    let pid = ProcessInfo.processInfo.processIdentifier

    self.server = try UnixSocketServer(path: variant.socketURL) { request in
      switch request {
      case .appDescription(let id):
        logger.info(
          "app received request id=\(id.uuidString, privacy: .public) pid=\(pid, privacy: .public)"
        )

        let requestName = "request-\(id.uuidString)"
        if let text = try? receipts.read(name: requestName) {
          logger.info(
            "app read \(receipts.url(forName: requestName).path, privacy: .public) text=\(text, privacy: .public) pid=\(pid, privacy: .public)"
          )
        } else {
          logger.error(
            "app could not read \(receipts.url(forName: requestName).path, privacy: .public) pid=\(pid, privacy: .public)"
          )
        }

        let answerName = "answer-\(id.uuidString)"
        if let url = try? receipts.write(answer, name: answerName) {
          logger.info(
            "app wrote \(url.path, privacy: .public) pid=\(pid, privacy: .public)"
          )
        }

        logger.info(
          "app sent progress id=\(id.uuidString, privacy: .public) pid=\(pid, privacy: .public)"
        )
        logger.info(
          "app sent answer id=\(id.uuidString, privacy: .public) text=\(answer, privacy: .public) pid=\(pid, privacy: .public)"
        )
        return [.progress(.started(id: id)), .answer(.appDescription(id: id, text: answer))]
      }
    }
    server.start()
  }
}
