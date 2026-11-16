import Foundation
import KumoLogic

extension FakeMega {
  public func createFolder(named name: String, in parent: MegaHandle) async throws -> MegaNode {
    _ = try fetchedEmail()
    await server.uploads.waitIfCreateFolderHeld(named: name)
    return try server.createFolder(named: name, in: parent, token: try signedInToken())
  }

  public func uploadFile(
    at url: URL,
    named name: String,
    in parent: MegaHandle,
    as token: MegaUploadToken,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> MegaNode {
    _ = try fetchedEmail()
    // The engine decides whether this call joins a resumed transfer. The SDK
    // itself starts a new transfer here, as it does when no transfer exists.
    server.uploads.recordUpload(named: name)
    server.uploads.recordProgress(named: name, progress)
    defer { server.uploads.clearProgress(named: name) }
    let size =
      (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
      .int64Value ?? 0
    progress(MegaTransferProgress(transferred: 0, total: size))
    if let failure = server.uploads.nextFailure() {
      throw failure
    }
    if await server.uploads.waitIfUploadHeldBeforeNode(token: token) {
      throw MegaError.cancelled
    }
    let node = try server.uploadFile(
      at: url,
      named: name,
      in: parent,
      token: try signedInToken()
    )
    // MEGA can report the new node before the transfer finishes. The change is
    // already in the feed at this point.
    let cancelled = await server.uploads.waitIfUploadHeld(token: token)
    if cancelled {
      throw MegaError.cancelled
    }
    progress(MegaTransferProgress(transferred: size, total: size))
    return node
  }

  // The protocol's cancel is async; the fake stops the run synchronously.
  // swiftlint:disable:next async_without_await
  public func cancelUpload(as token: MegaUploadToken) async {
    server.uploads.cancel(token)
  }

  public func resumedUploads() -> AsyncStream<MegaUploadResumption> {
    uploadResumptions
  }

  public func activeUploads() -> [MegaActiveUpload] {
    server.activeResumedUploads()
  }

  public func cancelActiveUpload(at path: URL) async {
    server.cancelResumedUpload(path: path)
    let deadline = Date().addingTimeInterval(5)
    while server.isResumedUploadActive(path: path), Date() < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  public func setUploadSpeedLimit(_ bytesPerSecond: Int64) -> Bool {
    server.setUploadSpeedLimit(bytesPerSecond)
  }

  public func setDownloadSpeedLimit(_: Int64) -> Bool {
    true
  }
}
