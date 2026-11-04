import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import KumoGfx

/// GFX-3's real run: a cold 16000 by 12000 TIFF takes longer to render than the
/// deadline, so QuickLook's request is cancelled while it is still running. The
/// numbers are recorded in `docs/research/mega-gfx-processor.md`.
@Suite("Graphics processor deadline", .serialized)
struct GfxDeadlineTests {
  @Test("GFX-3: a real QuickLook request is cancelled at its deadline")
  func cancelsARealQuickLookRequest() throws {
    let staging = try GfxSamples.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: staging) }
    let large = try makeLargeTIFF(width: 16_000, height: 12_000, in: staging)
    var records: [String] = []

    for _ in 0..<3 {
      let clone = try copy(large, into: staging)
      let recording = RecordingRendering()
      let renderer = GfxRenderer(
        uploadStagingDirectory: staging,
        deadline: 0.1,
        rendering: recording
      )
      let start = Date()
      #expect(!renderer.read(name: "huge.tiff", path: clone.path))
      let returned = Date()
      // Give a completion that QuickLook sends after the cancel time to land.
      Thread.sleep(forTimeInterval: 1)
      records.append(recording.record(start: start, returned: returned))
      #expect(recording.wasInFlightAtCancel, "the render finished before its deadline")
      #expect(recording.cancelled, "the request was not cancelled")
    }

    // The cancelled requests leave the generator usable.
    let photo = try GfxSamples.stage("photo.jpg", into: staging)
    let renderer = GfxRenderer(uploadStagingDirectory: staging)
    #expect(renderer.read(name: "photo.jpg", path: photo.path), "the next render failed")
    print(records.joined(separator: "\n"))
  }
}

/// Wraps the real QuickLook renderer and records one request's timings.
final class RecordingRendering: GfxRendering, @unchecked Sendable {
  private let inner: any GfxRendering = QuickLookGfxRendering()
  private let state = Mutex<State>(State())

  struct State {
    var started: Date?
    var completed: Date?
    var cancelledAt: Date?
    var error: String?
    var wasInFlightAtCancel = false
    var cancelled = false
  }

  var wasInFlightAtCancel: Bool { state.withLock { $0.wasInFlightAtCancel } }
  var cancelled: Bool { state.withLock { $0.cancelled } }

  func record(start: Date, returned: Date) -> String {
    state.withLock { state in
      func stamp(_ date: Date?) -> String {
        date.map { String(format: "%.0f ms", $0.timeIntervalSince(start) * 1000) } ?? "never"
      }
      return """
        render started \(stamp(state.started)), returned \(stamp(returned)), \
        cancel at \(stamp(state.cancelledAt)), completion \(stamp(state.completed)) \
        (\(state.error ?? "no error")), in flight at cancel \(state.wasInFlightAtCancel)
        """
    }
  }

  func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation {
    state.withLock { $0.started = Date() }
    let inner = inner.render(fileAt: url, contentType: contentType) { image, error in
      self.state.withLock { state in
        state.completed = Date()
        state.error = error.map { String(describing: $0) }
      }
      completion(image, error)
    }
    return Cancellation(owner: self, inner: inner)
  }

  final class Cancellation: GfxRenderCancellation, @unchecked Sendable {
    let owner: RecordingRendering
    let inner: any GfxRenderCancellation

    init(owner: RecordingRendering, inner: any GfxRenderCancellation) {
      self.owner = owner
      self.inner = inner
    }

    func cancel() {
      owner.didCancel()
      inner.cancel()
    }
  }

  func didCancel() {
    state.withLock { state in
      state.cancelledAt = Date()
      state.cancelled = true
      state.wasInFlightAtCancel = state.completed == nil
    }
  }
}

/// A 16000 by 12000 gray TIFF with noise, written uncompressed. The pixel count
/// and the uncompressed rows make the render outlast a short deadline; the file
/// is made at run time and never committed.
func makeLargeTIFF(width: Int, height: Int, in directory: URL) throws -> URL {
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
  var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
  for row in 0..<height {
    for column in 0..<width {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      bytes[row * stride + column] = UInt8(truncatingIfNeeded: seed >> 33)
    }
  }
  let url = directory.appendingPathComponent("huge.tiff")
  guard
    let image = context.makeImage(),
    let destination = CGImageDestinationCreateWithURL(
      url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
  else {
    throw CocoaError(.fileWriteUnknown)
  }
  let properties: [CFString: Any] = [
    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]
  ]
  CGImageDestinationAddImage(destination, image, properties as CFDictionary)
  guard CGImageDestinationFinalize(destination) else {
    throw CocoaError(.fileWriteUnknown)
  }
  return url
}

/// Copies a file to an extensionless 16-hex name inside `staging/domain`.
func copy(_ source: URL, into staging: URL) throws -> URL {
  let domain = staging.appendingPathComponent("domain", isDirectory: true)
  try FileManager.default.createDirectory(at: domain, withIntermediateDirectories: true)
  let clone = domain.appendingPathComponent(GfxSamples.cloneName())
  try FileManager.default.copyItem(at: source, to: clone)
  return clone
}
