import Foundation
import UniformTypeIdentifiers

/// A package is a folder the Mac shows as one document: its extension conforms
/// to `com.apple.package` (ADR-0005). Saving inside one reaches Kumo as an edit
/// of a file below a folder, and renaming or adding a file there breaks the
/// document, so a conflict inside one resolves at the package.
public enum MacPackage {
  /// Whether a folder with this name is a package. The extension's type has to
  /// conform to `com.apple.package`. `UTType(filenameExtension:)` answers with a
  /// dynamic type for `.rtfd`, so the tag lookup is the one that resolves the
  /// system's declaration (`docs/research/macos-packages.md`).
  public static func isPackage(name: String) -> Bool {
    let fileExtension = (name as NSString).pathExtension
    guard !fileExtension.isEmpty else { return false }
    return UTType(tag: fileExtension, tagClass: .filenameExtension, conformingTo: nil)?
      .conforms(to: .package) ?? false
  }
}
