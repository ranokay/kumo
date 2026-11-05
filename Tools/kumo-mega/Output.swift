import Foundation
import ImageIO
import KumoLogic

extension KumoMegaCLI {
  static func describe(_ node: MegaNode) -> String {
    let parent = node.parent.map(hex) ?? "-"
    let kind = node.kind == .folder ? "folder" : "file"
    let fingerprint = node.fingerprint ?? "-"
    let size = node.size.map { String($0) } ?? "-"
    let modified = node.modificationDate.map { String(epoch($0)) } ?? "-"
    return """
      NODE handle=\(hex(node.handle)) parent=\(parent) kind=\(kind) size=\(size) \
      created=\(epoch(node.creationDate)) modified=\(modified) \
      fingerprint=\(fingerprint) name=\(node.name)
      """
  }

  /// Writes MEGA's thumbnail and preview for the file at `path` into
  /// `directory` and describes each: its format, pixel size and byte count. A
  /// file MEGA holds no image of that kind for prints `none`.
  static func images(service: String, path: String, to directory: String) async throws {
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node = try await resolve(path, in: mega)
      guard node.kind == .file else { throw KumoMegaCLIError.notAFile(path: path) }
      let folder = URL(fileURLWithPath: directory, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      for kind in MegaImageKind.allCases {
        let url = folder.appendingPathComponent("\(node.name)-\(kind.rawValue)")
        do {
          try await mega.image(kind, of: node.handle, to: url)
          print("IMAGE kind=\(kind.rawValue) \(describeImage(url))")
        } catch MegaError.noImage {
          print("IMAGE kind=\(kind.rawValue) none")
        }
      }
    }
  }

  /// The format, pixel size and byte count of an image MEGA stores, read by
  /// ImageIO. MEGA pads its images, which ImageIO ignores.
  static func describeImage(_ url: URL) -> String {
    guard
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let type = CGImageSourceGetType(source) as String?,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else {
      return "unreadable"
    }
    let size =
      (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
      .int64Value ?? 0
    return "format=\(type) width=\(width) height=\(height) bytes=\(size)"
  }

  /// The file's Version chain, current first: each older Version is a child of
  /// the next newer node (`docs/research/mega-node-handles.md`).
  static func versions(service: String, path: String) async throws {
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node = try await resolve(path, in: mega)
      guard node.kind == .file else { throw KumoMegaCLIError.notAFile(path: path) }
      for version in try await mega.versions(of: node.handle) {
        print("VERSION \(describe(version))")
      }
    }
  }

  /// The Rubbish Bin's root and its children, read-only. Live scenarios check
  /// there what Kumo trashed or deleted for good.
  static func rubbish(service: String) async throws {
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let bin = try await mega.rubbishNode()
      print("RUBBISH \(describe(bin))")
      try await printChildren(of: bin, in: mega, recursive: false)
    }
  }
}
