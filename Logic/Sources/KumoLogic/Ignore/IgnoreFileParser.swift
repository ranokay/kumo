import Foundation

// MARK: - Parsers

extension IgnoreFile {
  enum NameRuleResult {
    case rule(IgnoreRule)
    case sync(Bool)
    case invalid(IgnoreInvalidReason)
  }

  private static let syncDirective = Array("sync:.megaignore".utf8)
  private static let largerDirective = Array("exclude-larger".utf8)
  private static let smallerDirective = Array("exclude-smaller".utf8)

  /// The SDK's `add(const string&, StringFilterPtrVector&, bool&)`
  /// (`src/syncfilter.cpp:1028-1229` at the pin). Each field is one byte and
  /// every field after the class is optional; the pattern starts after the
  /// first `:` the parser reaches.
  static func addNameRule(_ line: [UInt8]) -> NameRuleResult {
    // The SDK reads a C string, so a field read past the line sees its
    // terminator rather than a bounds error.
    var text = line
    text.append(0)

    let isInclusion: Bool
    switch line[0] {
    case 0x2B:  // "+"
      isInclusion = true
    case 0x2D:  // "-"
      isInclusion = false
    default:
      return .invalid(.syntax)
    }

    var index = 1

    // `+sync:.megaignore` and `-sync:.megaignore` are a directive, matched
    // exactly before any field or whitespace handling.
    if line[index...].elementsEqual(syncDirective) {
      return .sync(isInclusion)
    }

    let target = parseTarget(text, &index)
    let kindField = parseKind(text, &index)
    let (caseSensitive, isRegex) = parseStrategy(text, &index)

    guard text[index] == 0x3A else { return .invalid(.syntax) }  // ":"
    index += 1

    let resolvedKind =
      kindField.followsContent
      ? (line[index...].contains(0x2F) ? IgnoreRule.Kind.path : .name)  // "/"
      : kindField.kind

    // Ignore trailing whitespace. The SDK's guard is `m > n`, which the trim
    // can never make true, so an empty pattern is a valid glob that matches
    // only an empty name.
    var end = line.count
    while end > index, isSpace(line[end - 1]) {
      end -= 1
    }
    let patternBytes = Array(line[index..<end])

    guard let pattern = makePattern(patternBytes, isRegex: isRegex, caseSensitive: caseSensitive)
    else {
      return .invalid(.syntax)
    }

    return .rule(
      IgnoreRule(
        isInclusion: isInclusion,
        target: target,
        kind: resolvedKind,
        isInheritable: kindField.isInheritable,
        pattern: pattern
      )
    )
  }

  private static func parseTarget(_ text: [UInt8], _ index: inout Int) -> IgnoreRule.Target {
    switch text[index] {
    case 0x61:  // "a"
      index += 1
      return .all
    case 0x64:  // "d"
      index += 1
      return .folder
    case 0x66:  // "f"
      index += 1
      return .file
    case 0x73:  // "s"
      index += 1
      return .symlink
    default:
      return .all
    }
  }

  private struct KindField {
    let kind: IgnoreRule.Kind
    let isInheritable: Bool
    let followsContent: Bool
  }

  private static func parseKind(_ text: [UInt8], _ index: inout Int) -> KindField {
    switch text[index] {
    case 0x4E:  // "N"
      index += 1
      return KindField(kind: .name, isInheritable: false, followsContent: false)
    case 0x6E:  // "n"
      index += 1
      return KindField(kind: .name, isInheritable: true, followsContent: false)
    case 0x70:  // "p"
      index += 1
      return KindField(kind: .path, isInheritable: true, followsContent: false)
    default:
      return KindField(kind: .name, isInheritable: true, followsContent: true)
    }
  }

  private static func parseStrategy(
    _ text: [UInt8],
    _ index: inout Int
  ) -> (caseSensitive: Bool, isRegex: Bool) {
    switch text[index] {
    case 0x47:  // "G"
      index += 1
      return (true, false)
    case 0x67:  // "g"
      index += 1
      return (false, false)
    case 0x52:  // "R"
      index += 1
      return (true, true)
    case 0x72:  // "r"
      index += 1
      return (false, true)
    default:
      return (false, false)
    }
  }

  private static func makePattern(
    _ bytes: [UInt8],
    isRegex: Bool,
    caseSensitive: Bool
  ) -> IgnorePattern? {
    guard isRegex else {
      return .glob(GlobPattern(bytes, caseSensitive: caseSensitive))
    }
    guard let regex = PosixRegex(pattern: bytes, caseSensitive: caseSensitive) else {
      return nil
    }
    return .regex(regex)
  }

  /// The SDK's `add(const string&, SizeFilterPtr&)`
  /// (`src/syncfilter.cpp:889-1026` at the pin). Units are binary and either
  /// case. A bad line leaves the bounds parsed before it in place.
  static func addSizeRule(
    _ line: [UInt8],
    to filter: inout IgnoreSizeFilter?
  ) -> IgnoreInvalidReason? {
    guard let colon = line.firstIndex(of: 0x3A) else { return .syntax }

    let isUpper: Bool
    if line[..<colon].elementsEqual(largerDirective) {
      isUpper = true
    } else if line[..<colon].elementsEqual(smallerDirective) {
      isUpper = false
    } else {
      return .syntax
    }

    let limit: UInt64
    switch parseLimit(line, from: colon + 1) {
    case .success(let value):
      limit = value
    case .failure(let reason):
      return reason
    }

    var updated = filter ?? IgnoreSizeFilter()
    if isUpper {
      updated.upper = limit
    } else {
      updated.lower = limit
    }
    guard updated.lower != updated.upper else { return .equalSizeBounds }
    filter = updated
    return nil
  }

  /// `<n>[unit]` after the colon, `n` decimal and the unit one of `k`, `m`,
  /// `g` or `t` (`src/syncfilter.cpp:918-998` at the pin).
  private static func parseLimit(
    _ line: [UInt8],
    from start: Int
  ) -> Result<UInt64, IgnoreInvalidReason> {
    var index = start
    while index < line.count, isSpace(line[index]) {
      index += 1
    }
    guard index < line.count, isDigit(line[index]), let number = parseDigits(line, &index) else {
      return .failure(.syntax)
    }
    guard let shift = parseUnit(line, &index) else { return .failure(.syntax) }

    let (shifted, overflow) = number.multipliedReportingOverflow(by: 1 << shift)
    return overflow ? .failure(.unrepresentableLimit) : .success(shifted)
  }

  /// The optional unit letter and any trailing whitespace. A bare number at the
  /// end of the line is a shift of zero; nothing but whitespace may follow a
  /// unit.
  private static func parseUnit(_ line: [UInt8], _ index: inout Int) -> UInt64? {
    guard index < line.count else { return 0 }

    let shift: UInt64
    switch asciiLowercased(line[index]) {
    case 0x6B:  // "k"
      shift = 10
    case 0x6D:  // "m"
      shift = 20
    case 0x67:  // "g"
      shift = 30
    case 0x74:  // "t"
      shift = 40
    default:
      return nil
    }
    index += 1
    while index < line.count, isSpace(line[index]) {
      index += 1
    }
    guard index == line.count else { return nil }
    return shift
  }

  /// The decimal limit. `std::istream` fails on a value above 64 bits, which
  /// the SDK reports as a syntax error.
  private static func parseDigits(_ line: [UInt8], _ index: inout Int) -> UInt64? {
    var limit: UInt64 = 0
    while index < line.count, isDigit(line[index]) {
      let (scaled, scaleOverflow) = limit.multipliedReportingOverflow(by: 10)
      guard !scaleOverflow else { return nil }
      let (sum, sumOverflow) = scaled.addingReportingOverflow(UInt64(line[index] - 0x30))
      guard !sumOverflow else { return nil }
      limit = sum
      index += 1
    }
    return limit
  }

  /// The C library's `isspace` in the C locale, as `is_space` calls it
  /// (`src/utils.cpp:3811-3814` at the pin).
  static func isSpace(_ byte: UInt8) -> Bool {
    byte == 0x20 || (byte >= 0x09 && byte <= 0x0D)
  }

  private static func isDigit(_ byte: UInt8) -> Bool {
    byte >= 0x30 && byte <= 0x39
  }

  private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
    byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte
  }
}
