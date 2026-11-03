import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import KumoGfx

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

/// Counts the renders a `GfxRenderer` asks for, so GFX-1 can show one per file.
final class CountingRendering: GfxRendering, @unchecked Sendable {
  private let inner: any GfxRendering
  private let count = Mutex<Int>(0)

  init(inner: any GfxRendering = QuickLookGfxRendering()) {
    self.inner = inner
  }

  var renders: Int { count.withLock { $0 } }

  func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation {
    count.withLock { $0 += 1 }
    return inner.render(fileAt: url, contentType: contentType, completion: completion)
  }
}

/// Renders the first file late, after its caller gave up, and every later file
/// through QuickLook. It shows that a completion which arrives past the deadline
/// can't wake the next file's wait.
final class LateFirstRendering: GfxRendering, @unchecked Sendable {
  private let lateDelay: TimeInterval
  private let first = Mutex(true)
  private let inner: any GfxRendering = QuickLookGfxRendering()

  init(lateDelay: TimeInterval) {
    self.lateDelay = lateDelay
  }

  func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation {
    let isFirst = first.withLock { first in
      defer { first = false }
      return first
    }
    if isFirst {
      DispatchQueue.global().asyncAfter(deadline: .now() + lateDelay) {
        completion(nil, CocoaError(.fileReadUnknown))
      }
      return NoCancellation()
    }
    return inner.render(fileAt: url, contentType: contentType, completion: completion)
  }
}

struct NoCancellation: GfxRenderCancellation {
  func cancel() {}
}

@Suite("Graphics processor", .serialized)
struct GfxRendererTests {
  @Test(
    "GFX-1: every listed kind renders once as a 200 px thumbnail and a preview inside 1000 px",
    arguments: GfxSamples.all
  )
  // swiftlint:disable:next function_body_length
  func rendersEveryListedKind(_ name: String) throws {
    let staging = try GfxSamples.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: staging) }
    let clone = try GfxSamples.stage(name, into: staging)
    let counting = CountingRendering()
    let renderer = GfxRenderer(uploadStagingDirectory: staging, rendering: counting)

    try #require(renderer.read(name: name, path: clone.path), "\(name) did not render")
    #expect(counting.renders == 1, "\(name) rendered \(counting.renders) times")
    #expect(renderer.width > 0 && renderer.height > 0)

    let thumbnail = sdkCrop(
      width: renderer.width, height: renderer.height, cropWidth: 200, cropHeight: 0)
    let thumbnailData = try #require(
      renderer.imageData(
        width: thumbnail.width,
        height: thumbnail.height,
        originX: thumbnail.originX,
        originY: thumbnail.originY,
        cropWidth: thumbnail.cropWidth,
        cropHeight: thumbnail.cropHeight,
        allowsPNG: true
      )
    )
    let thumbnailSize = try imageSize(thumbnailData)
    #expect(thumbnailSize.width == 200 && thumbnailSize.height == 200)

    let preview = sdkCrop(
      width: renderer.width, height: renderer.height, cropWidth: 1000, cropHeight: 1000)
    let previewData = try #require(
      renderer.imageData(
        width: preview.width,
        height: preview.height,
        originX: preview.originX,
        originY: preview.originY,
        cropWidth: preview.cropWidth,
        cropHeight: preview.cropHeight,
        allowsPNG: false
      )
    )
    let previewSize = try imageSize(previewData)
    #expect(max(previewSize.width, previewSize.height) <= 1000)
    #expect(previewSize.width > 0 && previewSize.height > 0)

    // JPEG at 0.85, except a thumbnail the SDK allows PNG for when a pixel is
    // not fully opaque. QuickLook's image always has an alpha channel, so a
    // photo must still be JPEG.
    if name == "transparent.png" {
      #expect(isPNG(thumbnailData), "a transparent thumbnail was not PNG")
    } else {
      #expect(isJPEG(thumbnailData), "\(name)'s thumbnail was not JPEG")
    }
    #expect(isJPEG(previewData), "\(name)'s preview was not JPEG")

    // No metadata: the destination is given only the quality key, and the EXIF
    // segment ImageIO adds is dropped before the bytes leave the renderer.
    let source = try #require(CGImageSourceCreateWithData(previewData as CFData, nil))
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    #expect(properties?[kCGImagePropertyExifDictionary] == nil, "\(name) carried EXIF metadata")
    #expect(properties?[kCGImagePropertyGPSDictionary] == nil)
    #expect(properties?[kCGImagePropertyOrientation] == nil)

    renderer.free()
    #expect(renderer.width == 0)
  }

  @Test("GFX-2: a path outside the upload staging folder is refused")
  func refusesPathsOutsideStaging() throws {
    let root = try GfxSamples.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let staging = root.appendingPathComponent("Uploads", isDirectory: true)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    let inside = try GfxSamples.stage("photo.jpg", into: staging)
    let renderer = GfxRenderer(uploadStagingDirectory: staging)

    #expect(renderer.read(name: "photo.jpg", path: inside.path), "an inside clone was refused")
    #expect(
      renderer.read(
        name: "photo.jpg",
        path: staging.appendingPathComponent("domain/../domain/\(inside.lastPathComponent)").path
      ),
      "a path that stays inside was refused"
    )

    // A sibling folder that shares the staging folder's prefix.
    let sibling = root.appendingPathComponent("Uploads-other", isDirectory: true)
    try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
    let outside = sibling.appendingPathComponent("photo.jpg")
    try FileManager.default.copyItem(at: GfxSamples.url("photo.jpg"), to: outside)
    #expect(!renderer.read(name: "photo.jpg", path: outside.path))

    // A `..` path that leaves the folder.
    #expect(
      !renderer.read(name: "photo.jpg", path: "\(staging.path)/../Uploads-other/photo.jpg"))

    // A symlink inside the folder that points out.
    let link = staging.appendingPathComponent("domain/link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: outside.path)
    #expect(!renderer.read(name: "photo.jpg", path: link.path))

    // A file whose kind the list doesn't claim never reaches a render.
    let notes = staging.appendingPathComponent("domain/\(GfxSamples.cloneName())")
    try FileManager.default.copyItem(at: GfxSamples.url("notes.txt"), to: notes)
    #expect(!renderer.read(name: "notes.txt", path: notes.path))
  }

  @Test("GFX-3: a render past the deadline is cancelled, returns false, and isn't retried")
  func cancelsAtTheDeadline() throws {
    let staging = try GfxSamples.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: staging) }
    let clone = try GfxSamples.stage("photo.jpg", into: staging)
    let hanging = HangingRendering()
    let renderer = GfxRenderer(uploadStagingDirectory: staging, deadline: 0.2, rendering: hanging)

    let start = Date()
    #expect(!renderer.read(name: "photo.jpg", path: clone.path))
    let elapsed = Date().timeIntervalSince(start)
    #expect(elapsed >= 0.2, "the deadline returned after \(elapsed) s")
    #expect(elapsed < 2, "the deadline took \(elapsed) s")
    #expect(hanging.cancels == 1, "the request was not cancelled")
    #expect(hanging.renders == 1, "the render was retried")
    #expect(renderer.width == 0)
  }

  @Test("GFX-3: a completion that arrives after the deadline can't wake the next file")
  func lateCompletionDoesNotReachTheNextFile() throws {
    let staging = try GfxSamples.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: staging) }
    let first = try GfxSamples.stage("photo.jpg", into: staging)
    let second = try GfxSamples.stage("photo.png", into: staging)
    let renderer = GfxRenderer(
      uploadStagingDirectory: staging,
      deadline: 0.1,
      rendering: LateFirstRendering(lateDelay: 0.3)
    )

    #expect(!renderer.read(name: "photo.jpg", path: first.path))
    // The late completion lands here, after the first call returned.
    Thread.sleep(forTimeInterval: 0.5)
    #expect(renderer.read(name: "photo.png", path: second.path), "the next file did not render")
    #expect(renderer.width == 1000 && renderer.height == 665)
  }

  @Test("GFX-1: the format lists end in a dot and the SDK accepts every entry")
  func formatListsMatchTheSDKsParser() {
    for extensions in [GfxFormats.imageExtensions, GfxFormats.videoExtensions] {
      let list = GfxFormats.list(extensions)
      #expect(list.hasPrefix("."))
      #expect(list.hasSuffix("."))
      #expect(!list.contains(".."))
      for fileExtension in extensions {
        #expect(
          sdkMatches(list, fileName: "photo.\(fileExtension)"),
          "the SDK doesn't match .\(fileExtension)")
        #expect(
          sdkMatches(list, fileName: "IMG_0001.\(fileExtension.uppercased())"),
          "the SDK doesn't match .\(fileExtension.uppercased())")
        #expect(GfxFormats.claims(fileName: "IMG_0001.\(fileExtension.uppercased())"))
      }
      // The last entry is the one a missing trailing dot would lose.
      if let last = extensions.last {
        #expect(sdkMatches(list, fileName: "photo.\(last)"))
      } else {
        Issue.record("a format list is empty")
      }
    }
    #expect(GfxFormats.claims(fileName: "IMG_0001.JPG"))
    #expect(GfxFormats.claims(fileName: "_MG_1.CR3"))
    #expect(GfxFormats.contentType(forFileName: "IMG_0001.JPG") == UTType.jpeg)
    #expect(
      GfxFormats.contentType(forFileName: "_MG_1.CR3")
        == UTType("com.canon.cr3-raw-image"))
    #expect(!GfxFormats.claims(fileName: "notes.txt"))
    #expect(!GfxFormats.claims(fileName: "photo"))
  }
}

/// A render that never completes, so the deadline is the only thing that ends
/// it. It records the calls the processor makes.
final class HangingRendering: GfxRendering, @unchecked Sendable {
  private let state = Mutex<State>(State())

  struct State {
    var renders = 0
    var cancels = 0
  }

  var renders: Int { state.withLock { $0.renders } }
  var cancels: Int { state.withLock { $0.cancels } }

  func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation {
    state.withLock { $0.renders += 1 }
    return Cancellation(owner: self)
  }

  final class Cancellation: GfxRenderCancellation, @unchecked Sendable {
    let owner: HangingRendering

    init(owner: HangingRendering) {
      self.owner = owner
    }

    func cancel() {
      owner.didCancel()
    }
  }

  func didCancel() {
    state.withLock { $0.cancels += 1 }
  }
}
