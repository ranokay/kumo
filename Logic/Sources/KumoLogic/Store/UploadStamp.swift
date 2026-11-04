import Foundation

/// What a staged clone held when Kumo started an upload: its size and the
/// modification date to the millisecond. An APFS clone keeps the source's
/// modification date, so a replay of the same content keeps the stamp while a
/// newer save changes it. Milliseconds are the precision the store keeps, so a
/// stamp survives a database round trip unchanged.
public struct UploadStamp: Sendable, Equatable {
  public let size: Int64
  /// Milliseconds since 1970, or nil when the file system has no date.
  public let modifiedMilliseconds: Int64?

  public init(size: Int64, modifiedMilliseconds: Int64?) {
    self.size = size
    self.modifiedMilliseconds = modifiedMilliseconds
  }

  public init(size: Int64, modified: Date?) {
    self.size = size
    self.modifiedMilliseconds = modified.map {
      Int64(($0.timeIntervalSince1970 * 1000).rounded())
    }
  }

  /// A folder has no content to stamp.
  public static let folder = UploadStamp(size: -1, modifiedMilliseconds: nil)

  /// A transfer from a store written before stamps existed. It never matches a
  /// clone, so its retry supersedes instead of joining older bytes.
  public static let unknown = UploadStamp(size: -2, modifiedMilliseconds: nil)
}
