import Foundation
import KumoLogic

extension FakeMegaServer {
  /// The image the fake holds for a node, or nil when MEGA holds none.
  func image(_ kind: MegaImageKind, for handle: MegaHandle, email: String) -> Data? {
    state.withLock { state in
      guard let images = state.accounts[email]?.images[handle] else { return nil }
      switch kind {
      case .preview: return images.preview
      case .thumbnail: return images.thumbnail
      }
    }
  }

  /// Replaces the images the Account holds for a node, so a test can show the
  /// thumbnail fallback and a file with only one of the two.
  public func setImages(_ fileImages: MegaFileImages?, for handle: MegaHandle, email: String) {
    state.withLock { state in
      state.accounts[email]?.images[handle] = fileImages
    }
  }

  /// Makes one node's image fetch fail with `error`, so a test can show a
  /// failure for one file that leaves its call's other images alone. nil clears
  /// it.
  public func setImageError(_ error: MegaError?, for handle: MegaHandle, email: String) {
    state.withLock { state in
      state.accounts[email]?.imageErrors[handle] = error
    }
  }

  func imageError(for handle: MegaHandle, email: String) -> MegaError? {
    state.withLock { state in
      state.accounts[email]?.imageErrors[handle]
    }
  }

}
