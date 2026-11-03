import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What renders one file for the processor. The processor calls it once per
/// file, from the SDK's graphics thread.
public protocol GfxRendering: Sendable {
  /// Starts rendering `url` and returns a handle for a render the caller gives
  /// up on. The completion may arrive after `cancel()`; the processor discards
  /// it.
  func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation
}

/// Stops a render that has not completed.
public protocol GfxRenderCancellation: Sendable {
  func cancel()
}

/// Kumo's graphics processor (ADR-0019). It renders each file once through
/// `GfxRendering`, which QuickLook serves out of process, and cuts the two
/// images the SDK asks for from that one render.
///
/// The SDK calls one file at a time on one thread per `MegaApi`
/// (`src/gfx.cpp:93-120`, `src/megaapi_impl.cpp:11475-11489`), so the state here
/// needs no lock of its own.
public final class GfxRenderer: @unchecked Sendable {
  /// How long a file may take from `read` before Kumo gives up on it. The SDK
  /// sets no timeout of its own, and one stuck render would hold every later
  /// image of the Account.
  public static let defaultDeadline: TimeInterval = 10

  private let stagingRoot: String
  private let deadline: TimeInterval
  private let rendering: any GfxRendering
  private var image: CGImage?
  private var encoded: Data?

  /// `uploadStagingDirectory` is the folder every upload's clone lands in. A
  /// path outside it is refused, so the SDK adds no images to files it
  /// downloads.
  public init(
    uploadStagingDirectory: URL,
    deadline: TimeInterval = GfxRenderer.defaultDeadline,
    rendering: any GfxRendering = QuickLookGfxRendering()
  ) {
    stagingRoot = uploadStagingDirectory.standardizedFileURL.resolvingSymlinksInPath().path
    self.deadline = deadline
    self.rendering = rendering
  }

  /// The SDK's `readBitmap`: checks the file is one Kumo renders and inside the
  /// upload staging folder, then renders it once. A render that outlives the
  /// deadline is cancelled and reported as unreadable, and Kumo never retries
  /// it.
  public func read(name: String, path: String) -> Bool {
    free()
    guard GfxFormats.claims(fileName: name), isInsideStaging(path) else { return false }
    let box = RenderBox()
    let finished = DispatchSemaphore(value: 0)
    let request = rendering.render(
      fileAt: URL(fileURLWithPath: path),
      contentType: GfxFormats.contentType(forFileName: name)
    ) { rendered, _ in
      box.store(rendered)
      finished.signal()
    }
    if finished.wait(timeout: .now() + deadline) == .timedOut {
      request.cancel()
      // A completion that arrives after this writes into `box`, which is its
      // own request's state, and signals its own semaphore. It can't reach the
      // next file's wait or memory the caller freed (the defect in
      // `src/gfx/GfxProcCG.mm`).
      box.abandon()
      return false
    }
    guard let rendered = box.take() else { return false }
    image = rendered
    return true
  }

  /// The rendered image's size after its EXIF orientation is applied, as the SDK
  /// expects (`include/megaapi.h:15460-15490`).
  public var width: Int { image?.width ?? 0 }
  public var height: Int { image?.height ?? 0 }

  /// The SDK's `getBitmapDataSize` and `getBitmapData`: scale the rendered image
  /// to `width` by `height`, cut the rectangle the SDK computed, and encode it.
  /// JPEG at quality 0.85, the SDK's FreeImage quality
  /// (`src/gfx/freeimage.cpp:143`), except a thumbnail the SDK allows PNG for
  /// when some pixel is not fully opaque. The image carries no metadata.
  public func imageData(  // swiftlint:disable:this function_parameter_count
    width: Int,
    height: Int,
    originX: Int,
    originY: Int,
    cropWidth: Int,
    cropHeight: Int,
    allowsPNG: Bool
  ) -> Data? {
    encoded = nil
    guard let image, width > 0, height > 0, cropWidth > 0, cropHeight > 0 else { return nil }
    guard
      let rgba = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else {
      return nil
    }
    rgba.interpolationQuality = .high
    rgba.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    // QuickLook's image always has an alpha channel, so PNG needs a pixel that
    // isn't fully opaque, not just the channel.
    let transparent = hasTransparentPixel(rgba, width: width, height: height)
    guard let scaled = rgba.makeImage() else { return nil }
    let png = allowsPNG && transparent
    let composite = png ? scaled : flattenedOverWhite(scaled, width: width, height: height)
    guard let composite else { return nil }
    let cropped = composite.cropping(
      to: CGRect(x: originX, y: originY, width: cropWidth, height: cropHeight))
    guard let cropped else { return nil }

    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data,
        (png ? UTType.png : UTType.jpeg).identifier as CFString,
        1,
        nil
      )
    else {
      return nil
    }
    let properties: CFDictionary? =
      png
      ? nil
      : [
        kCGImageDestinationLossyCompressionQuality: 0.85
      ] as CFDictionary
    CGImageDestinationAddImage(destination, cropped, properties)
    guard CGImageDestinationFinalize(destination) else { return nil }
    // ImageIO writes an EXIF segment with the colour space and pixel sizes. Kumo
    // keeps no metadata, so the segment goes.
    encoded = png ? data as Data : GfxRenderer.withoutMetadata(data as Data)
    return encoded
  }

  /// The SDK's `freeBitmap`: the processing of this file is over.
  public func free() {
    image = nil
    encoded = nil
  }

  /// Drops the JPEG segments that carry metadata: APP1 (EXIF and XMP) and COM.
  /// Every other segment, the ICC profile included, stays.
  private static func withoutMetadata(_ data: Data) -> Data {
    let bytes = [UInt8](data)
    guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return data }
    var stripped = [UInt8](bytes[0..<2])
    var index = 2
    while index + 3 < bytes.count, bytes[index] == 0xFF {
      let marker = bytes[index + 1]
      // The scan starts here; the encoded picture runs to the end.
      if marker == 0xDA {
        stripped.append(contentsOf: bytes[index...])
        return Data(stripped)
      }
      let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
      guard length >= 2, index + 2 + length <= bytes.count else { break }
      let end = index + 2 + length
      if marker != 0xE1, marker != 0xFE {
        stripped.append(contentsOf: bytes[index..<end])
      }
      index = end
    }
    stripped.append(contentsOf: bytes[index...])
    return Data(stripped)
  }

  /// A resolved-path comparison at a directory boundary, so a sibling folder
  /// that shares the prefix, a `..` path and a symlink pointing out all fail.
  private func isInsideStaging(_ path: String) -> Bool {
    let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    return resolved == stagingRoot || resolved.hasPrefix(stagingRoot + "/")
  }

  private func hasTransparentPixel(_ context: CGContext, width: Int, height: Int) -> Bool {
    guard let pixels = context.data else { return false }
    let bytes = pixels.assumingMemoryBound(to: UInt8.self)
    let stride = context.bytesPerRow
    for row in 0..<height {
      for column in 0..<width where bytes[row * stride + column * 4 + 3] != 255 {
        return true
      }
    }
    return false
  }

  /// JPEG has no alpha, so the scaled image is drawn over white before it is
  /// cropped and encoded.
  private func flattenedOverWhite(_ image: CGImage, width: Int, height: Int) -> CGImage? {
    guard
      let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
    else {
      return nil
    }
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}

/// One render request's result. The completion writes here, and a request the
/// processor gave up on is marked abandoned so a late result is dropped.
private final class RenderBox: @unchecked Sendable {
  private let lock = NSLock()
  private var image: CGImage?
  private var abandoned = false

  func store(_ image: CGImage?) {
    lock.lock()
    if !abandoned {
      self.image = image
    }
    lock.unlock()
  }

  func abandon() {
    lock.lock()
    abandoned = true
    image = nil
    lock.unlock()
  }

  func take() -> CGImage? {
    lock.lock()
    defer { lock.unlock() }
    let value = image
    image = nil
    return value
  }
}
