import Foundation

/// A record beside an Account's item store that the store is being rebuilt with
/// new identifiers and a new epoch (ADR-0003, CONF-12).
///
/// The app writes it before it deletes the store and clears it only once the
/// provider has begun the system's re-import. While it exists the store holds
/// identifiers the system has not adopted yet, so a read of it answers for
/// identifiers nobody holds: an old one would come back `noSuchItem` and the
/// system would drop the file on disk, edits included. The extension therefore
/// answers retryably until the marker goes, and so does every read of an
/// identifier this store never minted, for as long as fileproviderd's disk import
/// runs.
public struct RebuildMarker: Sendable {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case writeFailed(String)

    public var description: String {
      switch self {
      case .writeFailed(let path): return "could not write the rebuild marker at \(path)"
      }
    }
  }

  public let url: URL

  public init(storeURL: URL) {
    url = URL(fileURLWithPath: storeURL.path + ".rebuilding")
  }

  public var isSet: Bool {
    FileManager.default.fileExists(atPath: url.path)
  }

  /// Writes the marker, or throws: without it the extension would answer for
  /// identifiers the old store issued, so a rebuild that cannot carry one must
  /// not start.
  public func set() throws {
    guard !isSet else { return }
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
      throw Failure.writeFailed(url.path)
    }
  }

  /// Best effort: a marker that cannot be removed leaves the Drive answering
  /// retryably, which is the safe state, and the next rebuild clears it.
  public func clear() {
    try? FileManager.default.removeItem(at: url)
  }
}
