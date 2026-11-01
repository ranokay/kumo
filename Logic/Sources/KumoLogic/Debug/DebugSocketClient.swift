#if KUMO_DEBUG
  import Foundation

  /// The live runner's client. The timeout covers the whole exchange, so the
  /// caller sets it longer than the request's own deadline.
  public struct DebugSocketClient: Sendable {
    public let path: URL
    public let token: String
    public let timeout: TimeInterval

    public init(path: URL, token: String, timeout: TimeInterval = 30) {
      self.path = path
      self.token = token
      self.timeout = timeout
    }

    public func send(_ request: DebugRequest) throws -> DebugAnswer {
      let reply = try UnixSocketClient<DebugMessage>(path: path, timeout: timeout).exchange(
        .request(DebugRequestEnvelope(token: token, request: request)),
        isAnswer: { message in
          if case .answer = message { true } else { false }
        }
      )
      guard case .answer(let answer) = reply else {
        throw UnixSocketError.unexpectedMessage
      }
      return answer
    }
  }
#endif
