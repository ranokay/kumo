import Foundation

/// The random 64-bit value Kumo mints as an item's File Provider identifier
/// (ADR-0003). It is always written as 16 lowercase hex characters and is
/// never derived from a MEGA handle.
public struct ItemIdentifier: Hashable, Sendable, Comparable, CustomStringConvertible, Codable {
  public let rawValue: UInt64

  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  /// Reads the 16 hex characters Kumo writes. A shorter or longer string is
  /// not an identifier.
  public init?(hex: String) {
    guard hex.count == 16, let value = UInt64(hex, radix: 16) else {
      return nil
    }
    self.rawValue = value
  }

  public static func < (lhs: ItemIdentifier, rhs: ItemIdentifier) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  public var hex: String {
    String(format: "%016llx", rawValue)
  }

  public var description: String {
    hex
  }

  /// A fresh random identifier. Zero is left out because it reads like a
  /// missing value in logs and diagnostics.
  public static func random() -> ItemIdentifier {
    ItemIdentifier(rawValue: UInt64.random(in: 1...UInt64.max))
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let hex = try container.decode(String.self)
    guard let identifier = ItemIdentifier(hex: hex) else {
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription: "an item identifier is 16 hex characters"
      )
    }
    self = identifier
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(hex)
  }
}
