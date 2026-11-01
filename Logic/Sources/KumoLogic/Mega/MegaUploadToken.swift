import Foundation

/// One run of an upload, so a superseded save can stop its transfer without
/// touching a newer upload of the same item.
public struct MegaUploadToken: Hashable, Sendable, CustomStringConvertible {
  public let rawValue: UInt64

  public init(rawValue: UInt64 = UInt64.random(in: 1...UInt64.max)) {
    self.rawValue = rawValue
  }

  public var description: String {
    String(format: "%016llx", rawValue)
  }
}
