import Foundation

/// A literal-only label for a message. It has no initializer that takes a
/// `String`, so a runtime name, path or email cannot become a label by
/// accident.
public struct LogLabel: Sendable, Equatable {
  let value: String

  public init(_ value: StaticString) {
    self.value = value.description
  }
}

/// A Kumo log message. It can only be built from literals, an `Int`, a `Bool`
/// or a `LogLabel`; names, paths, emails and user handles travel as `LogField`s
/// instead, never inside the message.
///
/// A runtime `String` does not compile here:
///
/// ```swift
/// let email = "ada@example.com"
/// let message: LogMessage = "signed in as \(email)"  // no matching overload
/// ```
public struct LogMessage: Sendable, Equatable, ExpressibleByStringInterpolation {
  public typealias StringLiteralType = StaticString

  public struct StringInterpolation: StringInterpolationProtocol {
    var text = ""

    public init(literalCapacity: Int, interpolationCount: Int) {
      text.reserveCapacity(literalCapacity + interpolationCount * 8)
    }

    public mutating func appendLiteral(_ literal: StaticString) {
      text += literal.description
    }

    public mutating func appendInterpolation(_ value: LogLabel) {
      text += value.value
    }

    public mutating func appendInterpolation(_ value: Int) {
      text += String(value)
    }

    public mutating func appendInterpolation(_ value: Bool) {
      text += String(value)
    }
  }

  public let text: String

  public init(stringLiteral value: StaticString) {
    self.text = value.description
  }

  public init(stringInterpolation: StringInterpolation) {
    self.text = stringInterpolation.text
  }
}

/// A value attached to a log line. Each case names what the value is, so the
/// Diagnostics export can hide the personal ones and keep the rest.
public enum LogField: Sendable, Equatable {
  case name(String)
  case path(String)
  case email(String)
  case userHandle(MegaHandle)
  case account(String)
  case identifier(String)
  case count(Int)
  case flag(Bool)
  case elapsedMilliseconds(Int)
  /// Kumo Dev's debug Drive text. It holds no personal data.
  case answer(String)
  /// A product or user-agent string. It holds no personal data.
  case version(String)
  /// The description is personal: an error can carry a path or an email.
  case error(domain: String, code: Int, description: String)

  /// Fills the domain and code from the error itself, so a Cocoa error keeps
  /// its `NSCocoaErrorDomain` and code and a `MegaError` keeps MEGA's code.
  /// The description stays the personal field.
  public static func error(_ error: any Error) -> LogField {
    let bridged = error as NSError
    return .error(
      domain: bridged.domain,
      code: bridged.code,
      description: String(describing: error)
    )
  }

  var key: String {
    switch self {
    case .name: return "name"
    case .path: return "path"
    case .email: return "email"
    case .userHandle: return "user_handle"
    case .account: return "account"
    case .identifier: return "identifier"
    case .count: return "count"
    case .flag: return "flag"
    case .elapsedMilliseconds: return "elapsed_ms"
    case .answer: return "answer"
    case .version: return "version"
    case .error: return "error"
    }
  }

  var jsonValue: Any {
    switch self {
    case .name(let value), .path(let value), .email(let value), .account(let value),
      .identifier(let value), .answer(let value), .version(let value):
      return value
    case .userHandle(let handle):
      return handle.hex
    case .count(let value), .elapsedMilliseconds(let value):
      return value
    case .flag(let value):
      return value
    case .error(let domain, let code, let description):
      return ["domain": domain, "code": code, "description": description]
    }
  }

  /// The summary unified logging receives as one `.private` value.
  var mirrorText: String {
    switch self {
    case .error(let domain, let code, let description):
      return "\(key)=\(domain):\(code) \(description)"
    case .userHandle(let handle):
      return "\(key)=\(handle.hex)"
    case .count(let value), .elapsedMilliseconds(let value):
      return "\(key)=\(value)"
    case .flag(let value):
      return "\(key)=\(value)"
    case .name(let value), .path(let value), .email(let value), .account(let value),
      .identifier(let value), .answer(let value), .version(let value):
      return "\(key)=\(value)"
    }
  }
}
