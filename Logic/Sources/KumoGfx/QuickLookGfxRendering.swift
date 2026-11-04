import CoreGraphics
import Foundation
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Renders one file through QuickLook, in the system's QuickLook service rather
/// than Kumo's process. It asks for one representation that fits 1000 by 1000 at
/// scale 1, the size the research note measured (`docs/research/mega-gfx-processor.md`).
public struct QuickLookGfxRendering: GfxRendering {
  public init() {}

  public func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation {
    let request = QLThumbnailGenerator.Request(
      fileAt: url,
      size: CGSize(width: 1000, height: 1000),
      scale: 1,
      representationTypes: .thumbnail
    )
    // The staged file has no extension, so QuickLook would otherwise derive no
    // type and render nothing.
    request.contentType = contentType
    QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
      representation, error in
      completion(representation?.cgImage, error)
    }
    return Cancellation(request: request)
  }

  private struct Cancellation: GfxRenderCancellation, @unchecked Sendable {
    let request: QLThumbnailGenerator.Request

    func cancel() {
      QLThumbnailGenerator.shared.cancel(request)
    }
  }
}
