import Foundation
import KumoLogic
import KumoMega
import Testing

/// DIAG-6 and DIAG-7: a real sign-in and resume write MEGA SDK lines through
/// Kumo's pipeline, the scrubber removes every secret, and worker-thread lines
/// carry their Account's non-personal label.
@Suite("DIAG-6: SDK logs carry no secrets", .serialized)
struct RedactedLogsSDKTests {
  @Test(arguments: [TestAccount.all[0]])
  func signInAndResumeLeaveNoSecrets(account: TestAccount) async throws {
    let credentials = try account.credentials()
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let logs = directory.url.appendingPathComponent("logs", isDirectory: true)
    let logger = KumoLogger(process: "sdk-test", directory: logs)

    KumoMegaLogging.start { time, level, source, message, account in
      logger.logSDK(
        time: time,
        level: level,
        source: source,
        message: message,
        account: account
      )
    }
    // Debug is the level the future Verbose logging switch uses. It is what
    // makes the SDK emit its cache database name and other secret shapes.
    KumoMegaLogging.setLevel(.debug)
    defer {
      KumoMegaLogging.setLevel(.info)
      KumoMegaLogging.stop()
    }

    try await signInAndResume(
      credentials: credentials,
      directory: directory,
      logger: logger,
      logs: logs
    )
  }

  private func signInAndResume(
    credentials: MegaCredentials,
    directory: TemporaryDirectory,
    logger: KumoLogger,
    logs: URL
  ) async throws {
    let first = MegaSDKAdapter(
      cacheDirectory: try directory.makeCacheDirectory(),
      accountLabel: "account-a"
    )
    var session: MegaSession?
    do {
      session = try await first.signIn(email: credentials.email, password: credentials.password)
      try await first.fetchNodes { _ in }

      let resumed = MegaSDKAdapter(
        cacheDirectory: try directory.makeCacheDirectory(),
        accountLabel: "account-b"
      )
      _ = try await resumed.resume(try #require(session))
      try await resumed.fetchNodes { _ in }

      logger.flush()
      try assertPipelineReachedTheFile(logs: logs)
      try assertNoSecrets(credentials: credentials, session: try #require(session), logs: logs)

      try await resumed.logout()
      try await first.logout()
    } catch {
      try? await first.logout()
      throw error
    }
  }

  private func assertPipelineReachedTheFile(logs: URL) throws {
    let lines = try readLines(in: logs)
    let sdkLines = lines.filter { $0["sdk"] as? Bool == true }
    #expect(sdkLines.count > 10, "only \(sdkLines.count) SDK lines reached the file")
    #expect(
      sdkLines.contains { ($0["message"] as? String)?.contains(LogScrubber.marker) == true },
      "no SDK line carried a redaction marker"
    )

    // DIAG-7: a worker-thread line the SDK does not prefix still carries the
    // Account's label.
    let resumedLines = sdkLines.filter {
      ($0["fields"] as? [String: Any])?["account"] as? String == "account-b"
    }
    #expect(!resumedLines.isEmpty, "no SDK line carried account-b")
    #expect(
      resumedLines.contains {
        guard let message = $0["message"] as? String else { return false }
        return !message.contains("account-b")
      },
      "every account-b line was only the SDK's own logging-name prefix"
    )
    #expect(
      sdkLines.contains {
        ($0["fields"] as? [String: Any])?["account"] as? String == "account-a"
      },
      "no SDK line carried account-a"
    )
  }

  private func assertNoSecrets(
    credentials: MegaCredentials,
    session: MegaSession,
    logs: URL
  ) throws {
    let text = try readText(in: logs)
    #expect(!text.contains(credentials.password), "the password reached the log")
    #expect(!text.contains(session.token), "the Session string reached the log")

    let decoded = try #require(Self.decodeBase64(session.token))
    #expect(decoded.count > 43)
    // The SDK logs the session ID with MEGA's Base64::btoa alphabet, and its
    // cache database name embeds bytes 16 to 42 of it.
    let rawSessionID = Data(decoded.suffix(43))
    let sessionID = Self.base64URL(rawSessionID)
    let cacheFragment = Self.base64URL(Data(rawSessionID.dropFirst(16).prefix(27)))
    #expect(!sessionID.isEmpty)
    #expect(!cacheFragment.isEmpty)
    #expect(!text.contains(sessionID), "the base64url session ID reached the log")
    #expect(!text.contains(cacheFragment), "the cache-name fragment reached the log")
    #expect(!text.contains("\"uh\""), "a login payload's uh reached the log")
    #expect(!text.contains("uh="), "a uh value reached the log")
    #expect(
      firstMatch(#"(?i)\bsid\s*=\s*(?!\[redacted\])"#, in: text) == nil,
      "an unredacted sid value reached the log"
    )
    #expect(
      firstMatch(#"(?i)\bsession_?id\s*[:=]\s*(?!\[redacted\])"#, in: text) == nil,
      "an unredacted sessionid value reached the log"
    )
    let cacheName = try NSRegularExpression(
      pattern: #"megaclient_statecache\d*_[^/\s"]+\.db"#
    )
    let range = NSRange(location: 0, length: (text as NSString).length)
    #expect(
      cacheName.firstMatch(in: text, range: range) == nil,
      "a cache database name reached the log"
    )
  }

  private func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
    guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
    return expression.firstMatch(
      in: text,
      range: NSRange(location: 0, length: (text as NSString).length)
    )
  }

  /// MEGA's `Base64::btoa` uses the URL-safe alphabet and omits padding.
  private static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static func decodeBase64(_ text: String) -> Data? {
    var padded = text.replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    let remainder = padded.count % 4
    if remainder != 0 {
      padded += String(repeating: "=", count: 4 - remainder)
    }
    return Data(base64Encoded: padded)
  }

  private func readLines(in directory: URL) throws -> [[String: Any]] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    let urls = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "jsonl" }
    var result: [[String: Any]] = []
    for url in urls {
      let text = try String(contentsOf: url, encoding: .utf8)
      for line in text.split(separator: "\n") {
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8))
        if let dictionary = object as? [String: Any] {
          result.append(dictionary)
        }
      }
    }
    return result
  }

  private func readText(in directory: URL) throws -> String {
    guard FileManager.default.fileExists(atPath: directory.path) else { return "" }
    let urls = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "jsonl" }
    return try urls.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
  }
}
