import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A gray TIFF with LZW compression, written at run time. It is large enough to
/// render slowly and small enough to upload, and it is never committed.
func makeTIFF(width: Int, height: Int, in directory: URL) throws -> URL {
  let space = CGColorSpaceCreateDeviceGray()
  guard
    let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: space,
      bitmapInfo: CGImageAlphaInfo.none.rawValue
    ),
    let pixels = context.data
  else {
    throw CocoaError(.fileWriteUnknown)
  }
  let bytes = pixels.assumingMemoryBound(to: UInt8.self)
  let stride = context.bytesPerRow
  for row in 0..<height {
    for column in 0..<width {
      bytes[row * stride + column] = UInt8(truncatingIfNeeded: (column + row) & 0xFF)
    }
  }
  let url = directory.appendingPathComponent("large-\(width)x\(height).tiff")
  guard
    let image = context.makeImage(),
    let destination = CGImageDestinationCreateWithURL(
      url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
  else {
    throw CocoaError(.fileWriteUnknown)
  }
  let properties: [CFString: Any] = [
    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]
  ]
  CGImageDestinationAddImage(destination, image, properties as CFDictionary)
  guard CGImageDestinationFinalize(destination) else {
    throw CocoaError(.fileWriteUnknown)
  }
  return url
}
