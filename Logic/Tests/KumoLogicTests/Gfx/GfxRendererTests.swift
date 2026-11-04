import CoreGraphics
import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import KumoGfx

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

/// Collects the reasons the renderer gives up, so a test can check them.
final class FailureRecorder: @unchecked Sendable {
  private let failures = Mutex<[GfxRenderFailure]>([])

  var recorded: [GfxRenderFailure] { failures.withLock { $0 } }

  func record(_ failure: GfxRenderFailure) {
    failures.withLock { $0.append(failure) }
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

    // No metadata on either image: the destination is given only the quality
    // key, and the metadata ImageIO writes is dropped before the bytes leave
    // the renderer.
    try expectNoMetadata(thumbnailData, kind: "thumbnail", name: name)
    try expectNoMetadata(previewData, kind: "preview", name: name)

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
    let recorder = FailureRecorder()
    let renderer = GfxRenderer(uploadStagingDirectory: staging)
    renderer.onFailure = recorder.record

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

    // Each refusal names its reason for the log, and carries no path.
    #expect(recorder.recorded == [.outsideStaging, .outsideStaging, .outsideStaging, .notListed])
  }

  @Test("GFX-3: a render past the deadline is cancelled, returns false, and isn't retried")
  func cancelsAtTheDeadline() throws {
    let staging = try GfxSamples.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: staging) }
    let clone = try GfxSamples.stage("photo.jpg", into: staging)
    let hanging = HangingRendering()
    let recorder = FailureRecorder()
    let renderer = GfxRenderer(uploadStagingDirectory: staging, deadline: 0.2, rendering: hanging)
    renderer.onFailure = recorder.record

    let start = Date()
    #expect(!renderer.read(name: "photo.jpg", path: clone.path))
    let elapsed = Date().timeIntervalSince(start)
    #expect(elapsed >= 0.2, "the deadline returned after \(elapsed) s")
    #expect(elapsed < 2, "the deadline took \(elapsed) s")
    #expect(hanging.cancels == 1, "the request was not cancelled")
    #expect(hanging.renders == 1, "the render was retried")
    #expect(renderer.width == 0)
    #expect(recorder.recorded == [.deadline])
  }

  @Test("GFX-3: a completion that arrives after the deadline can't wake the next file")
  func lateCompletionDoesNotReachTheNextFile() throws {
    let staging = try GfxSamples.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: staging) }
    let first = try GfxSamples.stage("photo.jpg", into: staging)
    let second = try GfxSamples.stage("photo.png", into: staging)
    let recorder = FailureRecorder()
    let renderer = GfxRenderer(
      uploadStagingDirectory: staging,
      deadline: 0.1,
      rendering: LateFirstRendering(lateDelay: 0.3)
    )
    renderer.onFailure = recorder.record

    #expect(!renderer.read(name: "photo.jpg", path: first.path))
    #expect(recorder.recorded == [.deadline])
    // The late completion lands here, after the first call returned.
    Thread.sleep(forTimeInterval: 0.5)
    #expect(renderer.read(name: "photo.png", path: second.path), "the next file did not render")
    #expect(renderer.width == 1000 && renderer.height == 665)
  }

  @Test("GFX-1: a thumbnail is PNG only when the pixels in the crop are transparent")
  func transparencyIsCheckedInTheCrop() throws {
    let staging = try GfxSamples.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: staging) }
    let domain = staging.appendingPathComponent("domain", isDirectory: true)
    try FileManager.default.createDirectory(at: domain, withIntermediateDirectories: true)
    // The 200 px thumbnail is cut from x 167 to 833 of the 1000 px sample, so a
    // strip at the left edge is outside it and a patch in the middle is inside.
    let outside = try transparentCopy(
      of: "photo.jpg", clearing: CGRect(x: 0, y: 0, width: 60, height: 665), in: domain)
    let inside = try transparentCopy(
      of: "photo.jpg", clearing: CGRect(x: 400, y: 200, width: 100, height: 100), in: domain)
    let renderer = GfxRenderer(uploadStagingDirectory: staging)

    for (url, expectedPNG) in [(outside, false), (inside, true)] {
      #expect(renderer.read(name: "transparent.png", path: url.path))
      let thumbnail = sdkCrop(
        width: renderer.width, height: renderer.height, cropWidth: 200, cropHeight: 0)
      let data = try #require(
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
      #expect(isPNG(data) == expectedPNG, "\(url.lastPathComponent) made the wrong format")
      renderer.free()
    }
  }

  @Test("GFX-3: the default deadline is 10 seconds, under ADR-0012's 30")
  func defaultDeadlineIsTenSeconds() {
    #expect(GfxRenderer.defaultDeadline == 10)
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
