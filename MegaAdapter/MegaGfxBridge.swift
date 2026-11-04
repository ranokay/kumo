import Foundation
import KumoGfx
import KumoLogic
import KumoMega

/// Adapts Kumo's renderer to the Objective-C interface the SDK's graphics
/// processor calls (ADR-0019). The SDK calls it on one graphics thread, one file
/// at a time, so the renderer behind it needs no lock of its own.
nonisolated final class MegaGfxBridge: NSObject, KumoMegaGfxRenderer, @unchecked Sendable {
  private let renderer: GfxRenderer
  private let logger: KumoLogger?

  init(renderer: GfxRenderer, logger: KumoLogger?) {
    self.renderer = renderer
    self.logger = logger
    super.init()
    // The renderer gives up on the SDK's graphics thread; the line carries the
    // reason and no name or path (ADR-0011).
    renderer.onFailure = { [weak logger] failure in
      MegaGfxBridge.log(failure, to: logger)
    }
  }

  convenience init(uploadStagingDirectory: URL, logger: KumoLogger?) {
    self.init(
      renderer: GfxRenderer(uploadStagingDirectory: uploadStagingDirectory),
      logger: logger
    )
  }

  private static func log(_ failure: GfxRenderFailure, to logger: KumoLogger?) {
    switch failure {
    case .notListed:
      logger?.info("the graphics processor refused a file it doesn't render")
    case .outsideStaging:
      logger?.info("the graphics processor refused a file outside the upload staging folder")
    case .deadline:
      logger?.warning("the graphics processor gave up on a file at its deadline")
    case .quickLook(let domain, let code):
      logger?.warning(
        "QuickLook could not render a file",
        .error(domain: domain, code: code, description: "")
      )
    case .noImage:
      logger?.warning("QuickLook returned no image for a file")
    case .encodeFailed:
      logger?.warning("the graphics processor could not encode an image")
    }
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
