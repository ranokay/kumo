import Foundation

/// A record beside an Account's item store that the store is being rebuilt with
/// new identifiers and a new epoch (ADR-0003, CONF-12).
///
/// The app writes it before it deletes the store and clears it only once the
/// provider has begun the system's re-import. While it exists the store holds
/// identifiers the system has not adopted yet, so a read of it answers for
/// identifiers nobody holds: an old one would come back `noSuchItem` and the
/// system would drop the file on disk, edits included. The extension therefore
/// answers retryably until the marker goes.
public struct RebuildMarker: Sendable {
  public let url: URL

  public init(storeURL: URL) {
    url = URL(fileURLWithPath: storeURL.path + ".rebuilding")
  }

  public var isSet: Bool {
    FileManager.default.fileExists(atPath: url.path)
  }

  /// Best effort: a full disk fails the write too, and the rebuild then runs
  /// without the marker. The app still holds the working-set signal and the
  /// system still has its old identifiers, so that failure is reported.
  public func set() {
    guard !isSet else { return }
    FileManager.default.createFile(atPath: url.path, contents: nil)
  }

  public func clear() {
    try? FileManager.default.removeItem(at: url)
  }
}
