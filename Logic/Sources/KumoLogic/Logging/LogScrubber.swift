import Foundation

/// Removes credentials from a log line before it reaches disk. It runs on
/// Kumo's lines and the MEGA SDK's alike.
///
/// The shapes come from `docs/research/diagnostics.md`: the SDK logs JSON
/// payloads, `sid=` URLs and its cache database name at debug, and Kumo's own
/// lines use `key=value` shapes.
public final class LogScrubber: @unchecked Sendable {
  public static let marker = "[redacted]"

  private struct Rule {
    let expression: NSRegularExpression
    let replacement: String
  }

  private let rules: [Rule]

  public init() {
    let patterns: [(String, String)] = [
      // A mega.nz link's fragment is its key.
      (#"(?i)((?:https?://)?mega\.nz/[^\s"'<>]*)#[^\s"'<>]*"#, "$1#\(Self.marker)"),
      // The SDK's cache database name embeds bytes 16 to 42 of the session ID
      // (`src/megaclient.cpp:12771-12778`, `src/db/sqlite.cpp:52-62`).
      (
        #"(?i)megaclient_statecache\d*_[^/\s"']+\.db"#,
        "megaclient_statecache\(Self.marker).db"
      ),
      // JSON payload fields, including the login payload's `uh` and the
      // response's `privk`, `k`, `sek` and `csid`.
      (
        #"(?i)"(password|passwd|pwd|passphrase|mfa|otp|totp|twofactor|two_factor|session|sessionid|session_id|token|sid|uh|privk|sek|csid|k|key|masterkey|sessionkey)"\s*:\s*"(?:\\.|[^"\\])*""#,
        "\"$1\":\"\(Self.marker)\""
      ),
      // `key=value` shapes in URLs and Kumo's own lines.
      (
        #"(?i)\b(password|passwd|pwd|passphrase|mfa|otp|totp|twofactor|two_factor|session|sessionid|session_id|token|sid|uh|privk|sek|csid|k|key|masterkey|sessionkey)\b\s*[=:]\s*(?:"(?:\\.|[^"\\])*"|'[^']*'|[^\s,&"']+)"#,
        "$1=\(Self.marker)"
      ),
      // A single-letter `k` only appears as a link key in a query string.
      (#"(?i)([?&]k=)[^&\s]+"#, "$1\(Self.marker)"),
      // Two-factor codes are numeric and often named `code`.
      (
        #"(?i)\b(mfa|otp|totp|twofactor|two_factor|code)\b\s*[=:]\s*[0-9]{4,8}\b"#,
        "$1=\(Self.marker)"
      ),
      // A bare Session string or session ID is a long base64 token. Sixteen-hex
      // item identifiers, node handles and prose are far shorter and survive.
      (
        #"(?<![A-Za-z0-9+/=_-])[A-Za-z0-9+_-]{43,}={0,2}(?![A-Za-z0-9+=_-])"#,
        Self.marker
      ),
    ]

    rules = patterns.compactMap { pattern, replacement in
      guard let expression = try? NSRegularExpression(pattern: pattern) else {
        assertionFailure("invalid log scrubber pattern: \(pattern)")
        return nil
      }
      return Rule(expression: expression, replacement: replacement)
    }
  }

  public func scrub(_ text: String) -> String {
    var result = text
    for rule in rules {
      let range = NSRange(location: 0, length: (result as NSString).length)
      result = rule.expression.stringByReplacingMatches(
        in: result,
        range: range,
        withTemplate: rule.replacement
      )
    }
    return result
  }
}
