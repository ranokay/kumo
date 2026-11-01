import Foundation

/// One run of a download. A cancel or a completion carries its run's token, so
/// a stale event never touches a newer download of the same file.
public struct MegaDownloadToken: Hashable, Sendable, CustomStringConvertible {
  public let rawValue: UUID

  public init(rawValue: UUID = UUID()) {
    self.rawValue = rawValue
  }

  public var description: String {
    rawValue.uuidString
  }
}
