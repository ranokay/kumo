import Foundation
import KumoLogic

/// The app's answer to one partial call: a clone of its streamed cache and the
/// range to take from it (ADR-0018).
struct PartialContentsAnswer: Sendable, Equatable {
  let path: URL
  let offset: Int64
  let length: Int64
  let handle: String
}

extension AppConnection {
  /// Asks the app for part of a file. The app answers with a clone of its
  /// streamed cache and the range to take from it (ADR-0018).
  func fetchPartialContents(
    id: UUID,
    domain: String,
    item: String,
    offset: Int64,
    length: Int64,
    alignment: Int64
  ) throws -> PartialContentsAnswer {
    let answer = try perform(
      .fetchPartialContents(
        id: id,
        domain: domain,
        item: item,
        offset: offset,
        length: length,
        alignment: alignment
      ),
      timeout: downloadTimeout
    ) { _ in
      // A streamed range reports no byte progress of its own.
    }
    switch answer {
    case .partialContents(let answerID, let path, let offset, let length, let handle):
      guard answerID == id else { throw Failure.malformedAnswer }
      return PartialContentsAnswer(
        path: URL(fileURLWithPath: path), offset: offset, length: length, handle: handle)
    case .cancelled:
      throw Failure.cancelled
    case .failure(_, let reason):
      throw Failure.fetchFailed(reason: reason)
    case .appDescription, .contents, .creationBegun, .reimported, .thumbnails, .uploaded,
      .modified, .deleted, .uploadFailure, .collision, .deletionRejected:
      throw Failure.serverUnreachable
    }
  }

  /// Tells the app the system cancelled the partial call. A lost cancel only
  /// leaves the read-ahead running until its idle timeout.
  func cancelPartial(id: UUID, domain: String, item: String) {
    let client = ExtensionSocketClient(path: variant.socketURL, timeout: 5)
    _ = try? client.exchange(
      .cancelPartialContents(id: id, domain: domain, item: item))
  }

}
