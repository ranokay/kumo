import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// The size a processor scales an image to and the rectangle it then cuts, as
/// `IGfxLocalProvider::transform` computes them (`src/gfx.cpp:246-285`).
struct Crop {
  let width: Int
  let height: Int
  let originX: Int
  let originY: Int
  let cropWidth: Int
  let cropHeight: Int
}

func sdkCrop(width: Int, height: Int, cropWidth: Int, cropHeight: Int) -> Crop {
  var scaledWidth = width
  var scaledHeight = height
  var cropWidth = cropWidth
  var cropHeight = cropHeight
  var originX = 0
  var originY = 0
  if cropHeight != 0 {
    if scaledHeight * cropWidth > scaledWidth * cropHeight {
      scaledWidth = scaledWidth * cropHeight / scaledHeight
      scaledHeight = cropHeight
    } else {
      scaledHeight = scaledHeight * cropWidth / scaledWidth
      scaledWidth = cropWidth
    }
    cropWidth = scaledWidth
    cropHeight = scaledHeight
  } else {
    if scaledWidth < scaledHeight {
      scaledHeight = scaledHeight * cropWidth / scaledWidth
      scaledWidth = cropWidth
    } else {
      scaledWidth = scaledWidth * cropWidth / scaledHeight
      scaledHeight = cropWidth
    }
    originX = (scaledWidth - cropWidth) / 2
    originY = (scaledHeight - cropWidth) / 3
    cropHeight = cropWidth
  }
  return Crop(
    width: scaledWidth,
    height: scaledHeight,
    originX: originX,
    originY: originY,
    cropWidth: cropWidth,
    cropHeight: cropHeight
  )
}

/// `isSupportedFormat` (`src/gfx.cpp:433-462`): the extension, lowercased with
/// its leading dot by `extensionOf` (`src/utils.cpp:4066-4091`), must appear in
/// the list with a `.` right after it.
func sdkMatches(_ list: String, fileName: String) -> Bool {
  let fileExtension = "." + (fileName as NSString).pathExtension.lowercased()
  guard fileExtension.count > 1, let range = list.range(of: fileExtension) else {
    return false
  }
  return list[range.upperBound...].first == "."
}

func imageSize(_ data: Data) throws -> (width: Int, height: Int) {
  let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
  let width = try #require(properties?[kCGImagePropertyPixelWidth] as? Int)
  let height = try #require(properties?[kCGImagePropertyPixelHeight] as? Int)
  return (width, height)
}

func isJPEG(_ data: Data) -> Bool {
  data.starts(with: [0xFF, 0xD8, 0xFF])
}

func isPNG(_ data: Data) -> Bool {
  data.starts(with: [0x89, 0x50, 0x4E, 0x47])
}

/// No EXIF, GPS, TIFF or orientation properties. A PNG also carries none of
/// ImageIO's own colour chunks or profile.
func expectNoMetadata(
  _ data: Data,
  kind: String,
  name: String,
  sourceLocation: SourceLocation = #_sourceLocation
) throws {
  let source = try #require(
    CGImageSourceCreateWithData(data as CFData, nil), sourceLocation: sourceLocation)
  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
  #expect(
    properties?[kCGImagePropertyExifDictionary] == nil,
    "\(name)'s \(kind) carried EXIF", sourceLocation: sourceLocation)
  #expect(
    properties?[kCGImagePropertyGPSDictionary] == nil,
    "\(name)'s \(kind) carried GPS", sourceLocation: sourceLocation)
  #expect(
    properties?[kCGImagePropertyTIFFDictionary] == nil,
    "\(name)'s \(kind) carried TIFF", sourceLocation: sourceLocation)
  #expect(
    properties?[kCGImagePropertyOrientation] == nil,
    "\(name)'s \(kind) carried an orientation", sourceLocation: sourceLocation)
  if isPNG(data) {
    #expect(
      properties?[kCGImagePropertyPNGDictionary] == nil,
      "\(name)'s \(kind) carried PNG metadata", sourceLocation: sourceLocation)
    #expect(
      properties?[kCGImagePropertyProfileName] == nil,
      "\(name)'s \(kind) carried a profile", sourceLocation: sourceLocation)
  }
}

/// Writes a PNG of the sample with `rect` fully transparent.
func transparentCopy(of name: String, clearing rect: CGRect, in directory: URL) throws -> URL {
  let source = try #require(CGImageSourceCreateWithURL(GfxSamples.url(name) as CFURL, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  let context = try #require(
    CGContext(
      data: nil,
      width: image.width,
      height: image.height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )
  )
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  context.clear(rect)
  let output = try #require(context.makeImage())
  let url = directory.appendingPathComponent("transparent-\(UUID().uuidString).png")
  let destination = try #require(
    CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
  )
  CGImageDestinationAddImage(destination, output, nil)
  #expect(CGImageDestinationFinalize(destination))
  return url
}
