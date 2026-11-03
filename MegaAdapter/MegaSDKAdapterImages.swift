import Foundation
import KumoLogic
import KumoMega

/// MEGA's `API_EINCOMPLETE`, which a cancelled attribute fetch finishes with
/// (`src/megaapi_impl.cpp:24344`).
extension MegaAPIError {
  static let incomplete = -13
}

extension MegaSDKAdapter {
  public func image(_ kind: MegaImageKind, of handle: MegaHandle, to url: URL) async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      client.fetchImage(
        ofKind: Self.layerKind(kind),
        node: handle.rawValue,
        destination: url.path
      ) { failure in
        if let failure {
          continuation.resume(throwing: Self.imageError(failure))
          return
        }
        continuation.resume()
      }
    }
  }

  // The protocol requires an async call; the SDK cancel is synchronous.
  // swiftlint:disable:next async_without_await
  public func cancelImage(_ kind: MegaImageKind, of handle: MegaHandle) async {
    client.cancelImage(ofKind: Self.layerKind(kind), node: handle.rawValue)
  }

  private static func layerKind(_ kind: MegaImageKind) -> KumoMegaImageKind {
    switch kind {
    case .preview: return .preview
    case .thumbnail: return .thumbnail
    }
  }

  /// A file MEGA holds no image for answers `API_ENOENT`, which is the only
  /// failure that means "no thumbnail" (ADR-0017). A cancelled fetch is a
  /// cancellation, not an error about the file.
  static func imageError(_ failure: KumoMegaFailure) -> MegaError {
    switch failure.code {
    case MegaAPIError.notFound: return .noImage
    case MegaAPIError.incomplete: return .cancelled
    default: return generalError(failure)
    }
  }
}
