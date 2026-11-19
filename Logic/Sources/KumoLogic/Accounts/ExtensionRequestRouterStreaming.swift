import Foundation

extension ExtensionRequestRouter {
  /// A partial call answers from the file's read-ahead; a failure the system
  /// retries, and a cancel answers as cancelled (ADR-0018).
  func fetchPartialContents(
    id: UUID,
    item: String,
    offset: Int64,
    length: Int64,
    alignment: Int64
  ) async -> SocketAnswer {
    guard let identifier = ItemIdentifier(hex: item) else {
      return .failure(id: id, reason: "not an item identifier")
    }
    do {
      let contents = try await engine.partialContents(
        item: identifier,
        call: id,
        offset: offset,
        length: length,
        alignment: alignment
      )
      return .partialContents(
        id: id,
        path: contents.path.path,
        offset: contents.offset,
        length: contents.length,
        handle: contents.handle.hex
      )
    } catch StreamFailure.cancelled {
      return .cancelled(id: id)
    } catch {
      return .failure(id: id, reason: String(describing: error))
    }
  }

  func cancelPartialContents(id: UUID, item: String) async -> SocketAnswer {
    guard let identifier = ItemIdentifier(hex: item) else {
      return .failure(id: id, reason: "not an item identifier")
    }
    await engine.cancelPartialContents(item: identifier, call: id)
    return .cancelled(id: id)
  }

}
