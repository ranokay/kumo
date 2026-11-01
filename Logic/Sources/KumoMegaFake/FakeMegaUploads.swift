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
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> MegaNode {
    _ = try fetchedEmail()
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
    await server.uploads.waitIfUploadHeld()
    progress(MegaTransferProgress(transferred: size, total: size))
    return node
  }
}
