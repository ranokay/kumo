import Foundation
import KumoLogic

extension AppConnection {
  /// Asks the app for a thumbnail call's images. Once the request is sent there
  /// is no deadline: ADR-0017 has the call wait while Kumo starts or a state
  /// clears, and the system cancels a request Finder no longer needs. Only a
  /// launch that doesn't bring the app's socket up inside `thumbnailLaunchWait`,
  /// or a connection that drops after the request was sent, ends it.
  func fetchThumbnails(
    id: UUID,
    domain: String,
    items: [String]
  ) throws -> [SocketThumbnail] {
    let answer = try perform(
      .fetchThumbnails(id: id, domain: domain, items: items),
      timeout: 0,
      launchWait: thumbnailLaunchWait
    ) { _ in
      // A thumbnail call reports no progress; Finder follows its Progress.
    }
    switch answer {
    case .thumbnails(let answerID, let images):
      guard answerID == id else { throw Failure.malformedAnswer }
      return images
    case .cancelled:
      throw Failure.cancelled
    case .failure:
      throw Failure.serverUnreachable
    default:
      throw Failure.malformedAnswer
    }
  }

  /// Tells the app the system cancelled a thumbnail call, so the app drops its
  /// fetches. Best effort, as `cancel` is for downloads.
  func cancelThumbnails(id: UUID, domain: String) {
    let client = ExtensionSocketClient(path: variant.socketURL, timeout: 5)
    _ = try? client.exchange(.cancelThumbnails(id: id, domain: domain))
  }
}
