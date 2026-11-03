import Foundation
import KumoGfx
import KumoMega

/// Adapts Kumo's renderer to the Objective-C interface the SDK's graphics
/// processor calls (ADR-0019). The SDK calls it on one graphics thread, one file
/// at a time, so the renderer behind it needs no lock of its own.
nonisolated final class MegaGfxBridge: NSObject, KumoMegaGfxRenderer, @unchecked Sendable {
  private let renderer: GfxRenderer

  init(renderer: GfxRenderer) {
    self.renderer = renderer
  }

  convenience init(uploadStagingDirectory: URL) {
    self.init(renderer: GfxRenderer(uploadStagingDirectory: uploadStagingDirectory))
  }

  func readFileNamed(_ name: String, atPath path: String) -> Bool {
    renderer.read(name: name, path: path)
  }

  func imageWidth() -> Int { renderer.width }

  func imageHeight() -> Int { renderer.height }

  func imageData(  // swiftlint:disable:this function_parameter_count
    forWidth width: Int,
    height: Int,
    px originX: Int,
    py originY: Int,
    rw cropWidth: Int,
    rh cropHeight: Int,
    allowsPNG: Bool
  ) -> Data? {
    renderer.imageData(
      width: width,
      height: height,
      originX: originX,
      originY: originY,
      cropWidth: cropWidth,
      cropHeight: cropHeight,
      allowsPNG: allowsPNG
    )
  }

  func freeImage() {
    renderer.free()
  }

  func imageFormats() -> String {
    GfxFormats.list(GfxFormats.imageExtensions)
  }

  func videoFormats() -> String {
    GfxFormats.list(GfxFormats.videoExtensions)
  }
}
