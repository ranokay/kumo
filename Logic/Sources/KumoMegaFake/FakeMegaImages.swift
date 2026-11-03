import Foundation
import KumoLogic

// The protocol requires an async cancel; the fake's control is synchronous.
// swiftlint:disable async_without_await

extension FakeMega {
  public func image(_ kind: MegaImageKind, of handle: MegaHandle, to url: URL) async throws {
    let email = try fetchedEmail()
    _ = try server.node(handle, email: email)
    if await server.images.waitIfStalled(handle, kind: kind) {
      throw MegaError.cancelled
    }
    if let error = server.imageError(for: handle, email: email) {
      throw error
    }
    guard let data = server.image(kind, for: handle, email: email) else {
      throw MegaError.noImage
    }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try data.write(to: url)
  }

  public func cancelImage(_ kind: MegaImageKind, of handle: MegaHandle) async {
    server.images.cancel(handle, kind: kind)
  }
}

// swiftlint:enable async_without_await
