import Foundation
import KumoLogic
import Testing

extension MegaContract {
  /// MEGA-16: `getPreview` and `getThumbnail` write MEGA's image for a file, and
  /// a file MEGA holds neither for answers `API_ENOENT`
  /// (`docs/research/mega-thumbnails.md`). The fake serves its own image bytes,
  /// so the two layers check the image's shape, not its content.
  public static func fetchesImages(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in
        // The image contract does not check fetch progress.
      }
      let directory = try imageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      // The second test Account's fixture holds no file with images.
      if let handle = context.fixture.imageFileHandle {
        let preview = directory.appendingPathComponent("preview")
        try await mega.image(.preview, of: handle, to: preview)
        let previewBytes = try Data(contentsOf: preview)
        #expect(!previewBytes.isEmpty, "MEGA returned an empty preview")
        #expect(isImage(previewBytes), "MEGA's preview is not an image format it stores")

        let thumbnail = directory.appendingPathComponent("thumbnail")
        try await mega.image(.thumbnail, of: handle, to: thumbnail)
        let thumbnailBytes = try Data(contentsOf: thumbnail)
        #expect(!thumbnailBytes.isEmpty, "MEGA returned an empty thumbnail")
        #expect(isImage(thumbnailBytes), "MEGA's thumbnail is not an image format it stores")
      }

      let missing = try #require(context.fixture.fileNode)
      await expectError(.noImage) {
        try await mega.image(
          .preview,
          of: missing.handle,
          to: directory.appendingPathComponent("missing-preview")
        )
      }
      await expectError(.noImage) {
        try await mega.image(
          .thumbnail,
          of: missing.handle,
          to: directory.appendingPathComponent("missing-thumbnail")
        )
      }
    }
  }

  /// JPEG, PNG or WebP: the formats MEGA stores and `getPreview` writes
  /// (`docs/research/mega-thumbnails.md`).
  private static func isImage(_ data: Data) -> Bool {
    if data.starts(with: [0xFF, 0xD8, 0xFF]) { return true }
    if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }
    if data.count >= 12, data.starts(with: Array("RIFF".utf8)),
      data.dropFirst(8).starts(with: Array("WEBP".utf8))
    {
      return true
    }
    return false
  }

  private static func imageDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-images-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}
