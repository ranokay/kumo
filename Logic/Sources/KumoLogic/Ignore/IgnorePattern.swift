import KumoRegex

/// One ignore rule's pattern, matched the way MEGA's `GlobMatcher` and
/// `RegexMatcher` match (`src/syncfilter.cpp:793-839` at v10.21.0, `d1c0cb7`).
enum IgnorePattern: Sendable {
  case glob(GlobPattern)
  case regex(PosixRegex)

  func matches(_ text: [UInt8]) -> Bool {
    switch self {
    case .glob(let glob):
      return glob.matches(text)
    case .regex(let regex):
      return regex.matches(text)
    }
  }
}

/// A port of the SDK's `wildcardMatch` (`src/utils.cpp:3293-3336` at the pin).
///
/// It matches UTF-8 bytes: `*` matches any run of bytes including `/`, `?`
/// matches one byte, and there are no `[...]` classes and no escape character.
/// A case-insensitive glob folds ASCII letters only, like `std::toupper` in the
/// C locale (`src/syncfilter.cpp:1273-1281`); other bytes pass through, so a
/// non-ASCII letter never matches its differently-cased form.
///
/// Both the text and the pattern must be consumed for a match: the SDK's
/// `wildcardMatch` is anchored at both ends.
struct GlobPattern: Sendable {
  private static let asterisk: UInt8 = 0x2A
  private static let questionMark: UInt8 = 0x3F

  private let pattern: [UInt8]
  private let caseSensitive: Bool

  init(_ pattern: [UInt8], caseSensitive: Bool) {
    self.pattern = caseSensitive ? pattern : pattern.map(Self.asciiUppercased)
    self.caseSensitive = caseSensitive
  }

  func matches(_ text: [UInt8]) -> Bool {
    wildcardMatch(caseSensitive ? text : text.map(Self.asciiUppercased))
  }

  /// The SDK's algorithm with indices in place of its pointers.
  private func wildcardMatch(_ text: [UInt8]) -> Bool {
    var textIndex = 0
    var patternIndex = 0
    var star = -1
    var starText = 0

    while textIndex < text.count {
      if patternIndex < pattern.count, pattern[patternIndex] == Self.asterisk {
        star = patternIndex
        starText = textIndex
        patternIndex += 1
      } else if patternIndex < pattern.count,
        pattern[patternIndex] == Self.questionMark || pattern[patternIndex] == text[textIndex]
      {
        patternIndex += 1
        textIndex += 1
      } else if star >= 0 {
        patternIndex = star + 1
        starText += 1
        textIndex = starText
      } else {
        return false
      }
    }

    while patternIndex < pattern.count, pattern[patternIndex] == Self.asterisk {
      patternIndex += 1
    }
    return patternIndex == pattern.count
  }

  private static func asciiUppercased(_ byte: UInt8) -> UInt8 {
    byte >= 0x61 && byte <= 0x7A ? byte - 0x20 : byte
  }
}

/// MEGA's regex engine: `std::regex` with `extended` and, for an `r` rule,
/// `icase` (`src/syncfilter.cpp:1250-1264` at the pin), matched over the whole
/// name or path (`:826-829`).
///
/// The pattern and the text are UTF-8 bytes, so `.` is one byte rather than one
/// character. `NSRegularExpression` runs ICU syntax instead.
final class PosixRegex: @unchecked Sendable {
  private let expression: OpaquePointer

  init?(pattern: [UInt8], caseSensitive: Bool) {
    let created = pattern.withUnsafeBufferPointer {
      kumo_regex_create($0.baseAddress, $0.count, !caseSensitive)
    }
    guard let created else { return nil }
    expression = created
  }

  deinit {
    kumo_regex_destroy(expression)
  }

  func matches(_ text: [UInt8]) -> Bool {
    text.withUnsafeBufferPointer {
      kumo_regex_matches(expression, $0.baseAddress, $0.count)
    }
  }
}
