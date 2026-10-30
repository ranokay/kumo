import Foundation

/// Why the parser rejected a line.
public enum IgnoreInvalidReason: Error, Sendable, Equatable {
  /// The line does not parse as a rule.
  case syntax
  /// The line is not valid UTF-8.
  case normalization
  /// A size limit shifted by its unit does not fit in 64 bits.
  case unrepresentableLimit
  /// The lower and the upper size bound are equal.
  case equalSizeBounds
}

/// The parsed contents of one `.megaignore` file.
///
/// A port of the SDK's `FilterChain::load` and its two rule parsers
/// (`src/syncfilter.cpp:529-601`, `:889-1026` and `:1028-1229` at v10.21.0,
/// `d1c0cb7`). Lines are read the way `readLines` reads them
/// (`src/utils.cpp:3242-3286`): a leading BOM is skipped, `\r` and `\n` split
/// lines, whitespace-only lines are dropped, `#` comments start only at column
/// 0, and every kept line is normalised to NFC.
///
/// Where MEGA aborts the whole file on a bad line, this keeps the valid rules
/// and size bounds apart from the invalid lines, each with its line number. The
/// caller decides what a partly valid file means; ADR-0008 keeps its last valid
/// version.
public struct IgnoreFile: Sendable {
  public struct InvalidLine: Sendable, Equatable {
    /// The line's number in the file, counted from 1.
    public let number: Int

    public let text: String

    public let reason: IgnoreInvalidReason
  }

  public let rules: [IgnoreRule]

  public let sizeFilter: IgnoreSizeFilter?

  public let invalidLines: [InvalidLine]

  /// The flag from the last `+sync:.megaignore` or `-sync:.megaignore` line.
  /// Kumo accepts both and always syncs `.megaignore` (ADR-0008), so nothing
  /// acts on this yet.
  public let syncsMegaignore: Bool

  public var isValid: Bool {
    invalidLines.isEmpty
  }

  public init(text: String) {
    self.init(bytes: Array(text.utf8))
  }

  public init(bytes: [UInt8]) {
    var parser = Parser()
    parser.parse(bytes)
    rules = parser.rules
    sizeFilter = parser.sizeFilter
    invalidLines = parser.invalidLines
    syncsMegaignore = parser.syncsMegaignore
  }

  /// One file's name and path rules, the SDK's `FilterChain::match`
  /// (`src/syncfilter.cpp:603-626` at the pin). Lines are scanned from the last
  /// one back, so the last matching line wins; `nil` means no line matched.
  ///
  /// The name and the path are normalised to NFC first, as the SDK does when it
  /// turns a local name into its cloud form (`LocalPath::utf8_normalize`,
  /// `src/localpath.cpp:575-610`, reached through `Path::toName`, `:1374-1379`).
  func match(
    name: String,
    path: String,
    kind: IgnoreItemKind,
    onlyInheritable: Bool
  ) -> IgnoreState? {
    let name = Array(name.precomposedStringWithCanonicalMapping.utf8)
    let path = Array(path.precomposedStringWithCanonicalMapping.utf8)

    for rule in rules.reversed() {
      if onlyInheritable, !rule.isInheritable { continue }
      guard rule.applies(to: kind), rule.matches(name: name, path: path) else { continue }
      return rule.isInclusion ? .included : .excluded
    }

    return nil
  }
}

/// Collects one file's rules, size bounds and invalid lines.
private struct Parser {
  var rules: [IgnoreRule] = []
  var sizeFilter: IgnoreSizeFilter?
  var invalidLines: [IgnoreFile.InvalidLine] = []
  var syncsMegaignore = false

  mutating func parse(_ bytes: [UInt8]) {
    var number = 0
    for line in Self.lines(in: bytes) {
      number += 1
      guard line.contains(where: { !IgnoreFile.isSpace($0) }) else { continue }
      guard let decoded = String(bytes: line, encoding: .utf8) else {
        appendInvalid(line, number: number, text: "", reason: .normalization)
        continue
      }
      let normalized = decoded.precomposedStringWithCanonicalMapping
      add(Array(normalized.utf8), number: number, text: normalized)
    }
  }

  private mutating func add(_ line: [UInt8], number: Int, text: String) {
    if line.first == 0x23 {  // "#"
      return
    }

    if line.first == 0x65 {  // "e": a size rule
      if let reason = IgnoreFile.addSizeRule(line, to: &sizeFilter) {
        appendInvalid(line, number: number, text: text, reason: reason)
      }
      return
    }

    switch IgnoreFile.addNameRule(line) {
    case .rule(let rule):
      rules.append(rule)
    case .sync(let flag):
      syncsMegaignore = flag
    case .invalid(let reason):
      appendInvalid(line, number: number, text: text, reason: reason)
    }
  }

  private mutating func appendInvalid(
    _ line: [UInt8],
    number: Int,
    text: String,
    reason: IgnoreInvalidReason
  ) {
    // A line that is not UTF-8 has no decoded text; show its bytes as
    // Latin-1 so every byte stays visible.
    let display = text.isEmpty ? (String(bytes: line, encoding: .isoLatin1) ?? "") : text
    invalidLines.append(
      IgnoreFile.InvalidLine(number: number, text: display, reason: reason))
  }

  /// The physical lines of the file, after the BOM. `\r\n`, `\r` and `\n`
  /// each end one line, so blank lines keep their numbers
  /// (`src/utils.cpp:3247-3286` at the pin splits lines the same way, then
  /// drops the whitespace-only ones).
  private static func lines(in bytes: [UInt8]) -> [[UInt8]] {
    var index = 0
    if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
      index = 3
    }

    var lines: [[UInt8]] = []
    while index < bytes.count {
      let start = index
      while index < bytes.count, bytes[index] != 0x0D, bytes[index] != 0x0A {
        index += 1
      }
      lines.append(Array(bytes[start..<index]))

      if index < bytes.count, bytes[index] == 0x0D {
        index += 1
        if index < bytes.count, bytes[index] == 0x0A {
          index += 1
        }
      } else if index < bytes.count {
        index += 1
      }
    }
    return lines
  }
}
