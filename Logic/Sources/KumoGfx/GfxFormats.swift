import Foundation
import UniformTypeIdentifiers

/// The file kinds the graphics processor claims, in the form the MEGA SDK reads
/// them (`src/gfx/external.cpp:70-90`, `src/gfx.cpp:433-462`).
public enum GfxFormats {
  /// Photos MEGA's desktop app renders (`src/gfx/freeimage.cpp:915-923`).
  public static let photos = [
    "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "gif", "webp", "avif", "bmp",
  ]

  /// Camera RAW. QuickLook renders the ones macOS supports; one it can't read
  /// fails its render, and the upload carries no images.
  public static let cameraRAW = [
    "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "dng", "orf", "raf", "rw2",
    "pef", "3fr", "fff", "iiq", "mrw", "erf", "mef", "mos", "kdc", "dcr", "x3f",
  ]

  /// Video. The SDK asks `isgfx`, not `isvideo`, before it renders an upload
  /// (`src/transfer.cpp:977-1000`), so these extensions belong to the image list
  /// too. `isvideo` reads the same ones for `hasToForceUpload`
  /// (`src/megaapi_impl.cpp:10035`).
  public static let video = [
    "mov", "mp4", "m4v", "3gp", "3gpp", "avi", "mkv", "webm", "mpeg", "mpg", "mts",
    "m2ts", "wmv",
  ]

  public static let documents = ["pdf"]

  /// Every extension `supportedImageFormats` returns. The order keeps an
  /// extension from being a prefix of one that comes earlier: the SDK's matcher
  /// takes the first `strstr` hit and requires a `.` right after it
  /// (`src/gfx.cpp:457-461`), so `.avi` must come before `.avif`, and `.tif`
  /// before `.tiff`. Video leads the list for that reason.
  public static var imageExtensions: [String] { cameraRAW + video + photos + documents }

  /// Every extension `supportedVideoFormats` returns.
  public static var videoExtensions: [String] { video }

  /// The SDK's list form: each extension with a leading dot and a trailing dot
  /// after the last one. `isSupportedFormat` finds the extension with `strstr`
  /// and then requires a `.` right after it (`src/gfx.cpp:457-461`), so a list
  /// without the trailing dot never matches its last entry.
  public static func list(_ extensions: [String]) -> String {
    "." + extensions.joined(separator: ".") + "."
  }

  public static func claims(fileName: String) -> Bool {
    guard let fileExtension = fileExtension(of: fileName) else { return false }
    return imageExtensions.contains(fileExtension)
  }

  /// The type QuickLook is told for a file. The staged clone has no extension
  /// (`Extension/ContentsUploading.swift:185`, `:221`), and QuickLook derives a
  /// missing type from the extension alone, so without this it renders nothing.
  /// `UTType` lowercases and accepts the aliases (`JPG`, `TIFF`, `HEIF`).
  public static func contentType(forFileName name: String) -> UTType? {
    guard let fileExtension = fileExtension(of: name) else { return nil }
    return UTType(filenameExtension: fileExtension)
  }

  /// The name's extension, lowercased. The SDK lowercases it too
  /// (`src/utils.cpp:4066-4091`), so `IMG_0001.JPG` matches the same entry as
  /// `photo.jpg`.
  private static func fileExtension(of name: String) -> String? {
    let fileExtension = (name as NSString).pathExtension.lowercased()
    return fileExtension.isEmpty ? nil : fileExtension
  }
}
