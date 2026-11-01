import Foundation

/// The fields `fileproviderctl evaluate` prints for the first item. The output
/// is not a plist, so the parser reads the `key = value;` lines of that item.
struct EvaluatedItem {
  let fields: [String: String]

  init(text: String) throws {
    guard let start = text.range(of: "fileproviderItems ="),
      let end = text.range(of: "\n    );", range: start.upperBound..<text.endIndex)
    else {
      throw LiveFailure.commandFailed("fileproviderctl evaluate printed no item:\n\(text)")
    }

    var fields: [String: String] = [:]
    for rawLine in text[start.upperBound..<end.lowerBound].split(separator: "\n") {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard let equals = line.firstIndex(of: "=") else { continue }
      let key = line[..<equals].trimmingCharacters(in: .whitespaces)
      var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
      if value.hasSuffix(";") {
        value.removeLast()
      }
      if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
        value = String(value.dropFirst().dropLast())
      }
      fields[key] = value
    }
    self.fields = fields
  }

  var identifier: String? { fields["itemIdentifier"] }
  var parentIdentifier: String? { fields["parentItemIdentifier"] }
  var filename: String? { fields["filename"] ?? fields["displayName"] }
  var isFolder: Bool? { fields["isFolder"].map { $0 == "1" } }
  var isDownloaded: Bool? { fields["isDownloaded"].map { $0 == "1" } }
  var isUploaded: Bool? { fields["isUploaded"].map { $0 == "1" } }
  var size: Int64? { fields["documentSize"].flatMap(Int64.init) }
  var creationDate: Date? { fields["creationDate"].flatMap(Self.date(from:)) }
  var modificationDate: Date? { fields["contentModificationDate"].flatMap(Self.date(from:)) }

  /// `versionIdentifier` is the content version's bytes as ASCII: 16 hex
  /// characters, which is the row's MEGA handle.
  var contentVersion: String? {
    guard let value = fields["versionIdentifier"],
      let prefix = value.range(of: "0x")
    else {
      return nil
    }
    let hex = value[prefix.upperBound...].prefix { $0.isHexDigit }
    guard let data = Self.data(fromHex: String(hex)) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  private static func date(from text: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
    return formatter.date(from: text)
  }

  private static func data(fromHex hex: String) -> Data? {
    guard hex.count % 2 == 0 else { return nil }
    var data = Data()
    data.reserveCapacity(hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
      data.append(byte)
      index = next
    }
    return data
  }
}
