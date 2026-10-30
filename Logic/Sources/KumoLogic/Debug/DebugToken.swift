#if KUMO_DEBUG
  import Foundation

  public struct DebugAuthorizer: Sendable, Equatable {
    public let token: String

    public init(token: String) {
      self.token = token
    }

    public func isAuthorized(_ envelope: DebugRequestEnvelope) -> Bool {
      !token.isEmpty && envelope.token == token
    }
  }

  /// The per-run credential in the app group. The live runner writes it before
  /// launching Kumo Dev; the app reads it before it starts the socket.
  public enum DebugToken {
    public static func read(from url: URL) -> String? {
      guard let data = try? Data(contentsOf: url),
        let token = String(data: data, encoding: .utf8)
      else {
        return nil
      }
      let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }

    public static func write(_ token: String, to url: URL) throws {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try Data(token.utf8).write(to: url, options: .atomic)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600],
        ofItemAtPath: url.path
      )
    }

    public static func make() -> String {
      UUID().uuidString.lowercased()
    }
  }

  extension Variant {
    /// The debug socket sits beside `kumo.sock` in the app group. The extension
    /// never reads it; only the debug app listens.
    public var debugSocketURL: URL {
      containerURL.appendingPathComponent("kumo-debug.sock")
    }

    public var debugSwitchesURL: URL {
      containerURL.appendingPathComponent(DebugSwitches.fileName)
    }

    public var debugTokenURL: URL {
      containerURL.appendingPathComponent("DebugSocket.token")
    }
  }
#endif
