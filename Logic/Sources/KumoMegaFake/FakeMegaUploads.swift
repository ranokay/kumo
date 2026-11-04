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
    // The SDK carries a resumed transfer on. A call joins it instead of
    // starting a second upload at the same staged path.
    if let joined = try await server.joinResumedUpload(path: url, progress: progress) {
      return joined
    }
    server.uploads.recordUpload(named: name)
    server.uploads.recordProgress(named: name, progress)
    defer { server.uploads.clearProgress(named: name) }
    let size =
      (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
      .int64Value ?? 0
    progress(MegaTransferProgress(transferred: 0, total: size))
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

  // The protocol's cancel is async; the fake cancels synchronously.
  // swiftlint:disable:next async_without_await
  public func cancelActiveUpload(at path: URL) async {
    server.cancelResumedUpload(path: path)
  }

  public func setUploadSpeedLimit(_ bytesPerSecond: Int64) -> Bool {
    server.setUploadSpeedLimit(bytesPerSecond)
  }
}
