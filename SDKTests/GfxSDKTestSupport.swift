import CoreGraphics
import Foundation
import ImageIO
import KumoGfx
import KumoLogic
import Synchronization
import Testing
import UniformTypeIdentifiers

extension TestSamples {
  /// Copies a sample into `<staging>/<domain>/<16 hex>`, the extensionless name
  /// the extension clones an upload to (`Extension/ContentsUploading.swift:185`,
  /// `:221`), and returns the clone and the cloud name the processor sees.
  /// Sixteen random bytes go after the sample so MEGA never answers with a
  /// server-side copy of an earlier upload; every decoder ignores them.
  static func stage(
    _ name: String,
    as cloudName: String? = nil,
    into staging: URL,
    domain: String,
    unique: Bool = true
  ) throws -> (path: URL, cloudName: String) {
    let folder = staging.appendingPathComponent(domain, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let clone = folder.appendingPathComponent(cloneName())
    if unique {
      var data = try Data(contentsOf: url(name))
      data.append(randomBytes(count: 16))
      try data.write(to: clone)
    } else {
      try FileManager.default.copyItem(at: url(name), to: clone)
    }
    return (clone, cloudName ?? name)
  }

  static func cloneName() -> String {
    let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    return String(hex.prefix(16))
  }

  /// The same as `stage(_:as:into:domain:)` for a file made at run time.
  static func stage(
    fileAt source: URL,
    as cloudName: String,
    into staging: URL,
    domain: String
  ) throws -> (path: URL, cloudName: String) {
    let folder = staging.appendingPathComponent(domain, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let clone = folder.appendingPathComponent(cloneName())
    try FileManager.default.copyItem(at: source, to: clone)
    let handle = try FileHandle(forWritingTo: clone)
    try handle.seekToEnd()
    try handle.write(contentsOf: randomBytes(count: 16))
    try handle.close()
    return (clone, cloudName)
  }
}

/// One signed-in Account with a run folder under `/Kumo tests/` and an upload
/// staging folder of its own.
struct GfxRun {
  let account: TestAccount
  let mega: MegaSDKAdapter
  let run: MegaNode
  let staging: URL
  let directory: TemporaryDirectory

  /// Stages a sample as an extensionless clone and uploads it under `cloudName`.
  func upload(_ sample: String, as cloudName: String? = nil, into folder: MegaNode? = nil)
    async throws -> MegaNode
  {
    let staged = try TestSamples.stage(
      sample, as: cloudName, into: staging, domain: "domain")
    return try await mega.uploadFile(
      at: staged.path, named: staged.cloudName, in: (folder ?? run).handle)
  }

  /// Uploads bytes that aren't one of the samples, such as a file QuickLook
  /// can't read, as an extensionless clone with `cloudName`.
  func upload(contents: Data, as cloudName: String, into folder: MegaNode? = nil) async throws
    -> MegaNode
  {
    let staged = try stage(contents, as: cloudName)
    return try await mega.uploadFile(
      at: staged.path, named: staged.cloudName, in: (folder ?? run).handle)
  }

  func stage(_ contents: Data, as cloudName: String) throws -> (path: URL, cloudName: String) {
    let folder = staging.appendingPathComponent("domain", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let clone = folder.appendingPathComponent(TestSamples.cloneName())
    try contents.write(to: clone)
    return (clone, cloudName)
  }

  /// Stages a file made at run time, such as the large TIFF the deadline and
  /// concurrency runs use, under an extensionless clone.
  func stage(fileAt source: URL, as cloudName: String) throws -> (path: URL, cloudName: String) {
    let folder = staging.appendingPathComponent("domain", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let clone = folder.appendingPathComponent(TestSamples.cloneName())
    try FileManager.default.copyItem(at: source, to: clone)
    let handle = try FileHandle(forWritingTo: clone)
    try handle.seekToEnd()
    try handle.write(contentsOf: TestSamples.randomBytes(count: 16))
    try handle.close()
    return (clone, cloudName)
  }

  /// Uploads a file made at run time under `cloudName`.
  func upload(fileAt source: URL, as cloudName: String, into folder: MegaNode? = nil)
    async throws -> MegaNode
  {
    let staged = try stage(fileAt: source, as: cloudName)
    return try await mega.uploadFile(
      at: staged.path, named: staged.cloudName, in: (folder ?? run).handle)
  }

  /// MEGA's image for the node, or nil when MEGA holds none of that kind.
  func image(_ kind: MegaImageKind, of handle: MegaHandle) async throws -> (
    width: Int, height: Int
  )? {
    let url = directory.url.appendingPathComponent("\(kind.rawValue)-\(handle.hex)")
    do {
      try await mega.image(kind, of: handle, to: url)
    } catch MegaError.noImage {
      return nil
    }
    return try imageSize(at: url)
  }

  func thumbnailSize(of handle: MegaHandle) async throws -> (width: Int, height: Int)? {
    try await image(.thumbnail, of: handle)
  }

  func previewSize(of handle: MegaHandle) async throws -> (width: Int, height: Int)? {
    try await image(.preview, of: handle)
  }
}

/// Signs `account` in, makes a run folder, and always logs out.
func withGfxRun<T>(
  account: TestAccount = TestAccount.all[0],
  renderer: GfxRenderer? = nil,
  staging: URL? = nil,
  _ body: (GfxRun) async throws -> T
) async throws -> T {
  let credentials = try account.credentials()
  let directory = try TemporaryDirectory()
  let cache = try directory.makeCacheDirectory()
  let uploads = staging ?? directory.url.appendingPathComponent("Uploads", isDirectory: true)
  try FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true)
  let mega = MegaSDKAdapter(
    cacheDirectory: cache,
    uploadStagingDirectory: uploads,
    renderer: renderer
  )
  do {
    _ = try await mega.signIn(email: credentials.email, password: credentials.password)
    try await mega.fetchNodes { _ in }
    let root = try await mega.rootNode()
    let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)
    let value = try await MegaTestRun.withRun(
      mega,
      testsFolder: tests,
      runID: MegaTestRun.runID()
    ) { run in
      try await body(
        GfxRun(
          account: account, mega: mega, run: run, staging: uploads, directory: directory))
    }
    try await mega.logout()
    return value
  } catch {
    try? await mega.logout()
    throw error
  }
}

func imageSize(at url: URL) throws -> (width: Int, height: Int) {
  let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
  let width = try #require(properties?[kCGImagePropertyPixelWidth] as? Int)
  let height = try #require(properties?[kCGImagePropertyPixelHeight] as? Int)
  return (width, height)
}

/// Expects MEGA's 200 by 200 thumbnail and a preview that fits in 1000 px.
func expectBothImages(
  _ run: GfxRun, of node: MegaNode, sourceLocation: SourceLocation = #_sourceLocation
)
  async throws
{
  let thumbnail = try #require(
    try await run.thumbnailSize(of: node.handle),
    "MEGA has no thumbnail for \(node.name)",
    sourceLocation: sourceLocation
  )
  #expect(
    thumbnail.width == 200 && thumbnail.height == 200,
    "the thumbnail is \(thumbnail.width) by \(thumbnail.height)",
    sourceLocation: sourceLocation
  )
  let preview = try #require(
    try await run.previewSize(of: node.handle),
    "MEGA has no preview for \(node.name)",
    sourceLocation: sourceLocation
  )
  #expect(
    max(preview.width, preview.height) <= 1000,
    "the preview is \(preview.width) by \(preview.height)",
    sourceLocation: sourceLocation
  )
}

func expectNoImages(
  _ run: GfxRun, of node: MegaNode, sourceLocation: SourceLocation = #_sourceLocation
) async throws {
  #expect(
    try await run.thumbnailSize(of: node.handle) == nil,
    "MEGA has a thumbnail for \(node.name)",
    sourceLocation: sourceLocation
  )
  #expect(
    try await run.previewSize(of: node.handle) == nil,
    "MEGA has a preview for \(node.name)",
    sourceLocation: sourceLocation
  )
}

/// Renders through QuickLook except for one content type, which it never
/// completes. The processor's deadline is the only thing that ends it.
final class HangForContentTypeRendering: GfxRendering, @unchecked Sendable {
  private let hanging: UTType
  private let inner: any GfxRendering = QuickLookGfxRendering()
  private let cancels = Mutex<Int>(0)

  init(hanging: UTType) {
    self.hanging = hanging
  }

  var cancelCount: Int { cancels.withLock { $0 } }

  func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation {
    if contentType == hanging {
      return Cancellation(owner: self)
    }
    return inner.render(fileAt: url, contentType: contentType, completion: completion)
  }

  func didCancel() {
    cancels.withLock { $0 += 1 }
  }

  private final class Cancellation: GfxRenderCancellation, @unchecked Sendable {
    let owner: HangForContentTypeRendering

    init(owner: HangForContentTypeRendering) {
      self.owner = owner
    }

    func cancel() {
      owner.didCancel()
    }
  }
}

/// Holds each Account's render until every Account's render has started, so a
/// run only finishes when the Accounts really render in parallel. A serialised
/// renderer would wait out the timeout and fail the test.
final class RenderBarrier: @unchecked Sendable {
  private let lock = NSCondition()
  private let accounts: Set<String>
  private var started: Set<String> = []
  private var timedOut = false
  private let timeout: TimeInterval

  init(accounts: [String], timeout: TimeInterval = 5) {
    self.accounts = Set(accounts)
    self.timeout = timeout
  }

  var didTimeOut: Bool {
    lock.lock()
    defer { lock.unlock() }
    return timedOut
  }

  func arrive(_ account: String) {
    lock.lock()
    started.insert(account)
    lock.broadcast()
    let deadline = Date().addingTimeInterval(timeout)
    while started.count < accounts.count {
      if !lock.wait(until: deadline) {
        timedOut = true
        break
      }
    }
    lock.unlock()
  }
}

final class BarrierRendering: GfxRendering, @unchecked Sendable {
  let account: String
  let barrier: RenderBarrier
  private let inner: any GfxRendering = QuickLookGfxRendering()

  init(account: String, barrier: RenderBarrier) {
    self.account = account
    self.barrier = barrier
  }

  func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation {
    barrier.arrive(account)
    return inner.render(fileAt: url, contentType: contentType, completion: completion)
  }
}

/// Records when each render started and completed, for the note's concurrency
/// measurement.
final class RecordingRendering: GfxRendering, @unchecked Sendable {
  struct Window: Sendable {
    let started: Date
    var completed: Date?
  }

  private let inner: any GfxRendering = QuickLookGfxRendering()
  private let windows = Mutex<[Window]>([])

  var recorded: [Window] { windows.withLock { $0 } }

  func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation {
    let index = windows.withLock { windows -> Int in
      windows.append(Window(started: Date()))
      return windows.count - 1
    }
    return inner.render(fileAt: url, contentType: contentType) { image, error in
      self.windows.withLock { windows in
        windows[index].completed = Date()
      }
      completion(image, error)
    }
  }
}
