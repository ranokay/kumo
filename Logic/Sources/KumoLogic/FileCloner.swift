import Darwin
import Foundation

/// Copies a file on the same volume without duplicating its bytes. The File
/// Provider header requires the extension to hand the system a new file, not
/// the one Kumo keeps (`NSFileProviderReplicatedExtension.h:344-356`).
public enum FileCloner {
  public enum Failure: Error, CustomStringConvertible {
    case cloneFailed(String, Int32)

    public var description: String {
      switch self {
      case .cloneFailed(let path, let code):
        return "could not clone \(path): errno \(code)"
      }
    }
  }

  /// Clones over an existing file in one rename, so a reader that already has
  /// the old file open keeps its bytes and a later open sees the new clone. A
  /// replayed upload replaces a stale clone this way.
  public static func replaceClone(from source: URL, to destination: URL) throws {
    let manager = FileManager.default
    try manager.createDirectory(
      at: destination.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let temporary = destination.deletingLastPathComponent()
      .appendingPathComponent(".upload-\(UUID().uuidString.lowercased())")
    try clone(from: source, to: temporary)
    if rename(temporary.path, destination.path) != 0 {
      let code = errno
      try? manager.removeItem(at: temporary)
      throw Failure.cloneFailed(destination.path, code)
    }
  }

  public static func clone(from source: URL, to destination: URL) throws {
    let manager = FileManager.default
    try manager.createDirectory(
      at: destination.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try? manager.removeItem(at: destination)
    if clonefile(source.path, destination.path, 0) == 0 {
      return
    }
    let code = errno
    guard code == ENOTSUP || code == EXDEV || code == EINVAL else {
      throw Failure.cloneFailed(source.path, code)
    }
    try manager.copyItem(at: source, to: destination)
  }
}
