import CryptoKit
import Foundation

/// The fake's file fingerprint. MEGA's own value is four CRC32s plus the
/// file's modification time (`FileFingerprint::serializefingerprint`), so a
/// stored node and a local file match only when their bytes and mtimes do. The
/// fake keeps the same shape with a digest it can compute on both sides.
public enum FakeFingerprint {
  public static func of(contents: Data, modified: Date?) -> String {
    var hasher = SHA256()
    hasher.update(data: contents)
    let digest = hasher.finalize()
    let seconds = Int64((modified ?? .distantPast).timeIntervalSince1970.rounded())
    return "\(Data(digest.prefix(16)).base64EncodedString()):\(seconds)"
  }

  /// The fingerprint of a local file, read as the SDK reads it: the bytes and
  /// the file's modification time.
  public static func of(fileAt url: URL) -> String? {
    guard
      let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
      let contents = try? Data(contentsOf: url)
    else {
      return nil
    }
    return of(contents: contents, modified: attributes[.modificationDate] as? Date)
  }
}
