/// The answers a request gets before the engine's own work runs: the Account is
/// offline for a live test, or the call names an identifier from the store a
/// rebuild replaced (ADR-0003, CONF-12).
extension AccountEngine {
  #if KUMO_DEBUG
    public func setRefusedUploads(_ code: SocketUploadFailureCode?) {
      refusedUploadCode = code
    }

    public func refusedUploads() -> SocketUploadFailureCode? {
      refusedUploadCode
    }

    /// The answer that ends the request here, or nil to let it through.
    func refusal(for request: SocketRequest) -> SocketAnswer? {
      if let code = refusedUploadCode, Self.isWrite(request) {
        return .uploadFailure(
          id: request.requestID,
          reason: "Kumo Dev refused the write for UPLOAD-6",
          code: code
        )
      }
      if offline, let answer = Self.offlineAnswer(for: request) {
        return answer
      }
      return storeRefusal(for: request)
    }

    private static func isWrite(_ request: SocketRequest) -> Bool {
      switch request {
      case .upload, .modify, .delete, .beginCreation, .reimport:
        return true
      case .appDescription, .fetchContents, .cancelFetch, .fetchPartialContents,
        .cancelPartialContents, .fetchThumbnails, .cancelThumbnails:
        return false
      }
    }
  #else
    /// The answer that ends the request here, or nil to let it through.
    func refusal(for request: SocketRequest) -> SocketAnswer? {
      storeRefusal(for: request)
    }
  #endif

  /// A call naming an identifier from the store a rebuild replaced waits for
  /// the re-import (ADR-0003, CONF-12).
  private func storeRefusal(for request: SocketRequest) -> SocketAnswer? {
    guard let identifier = Self.namedIdentifier(in: request) else { return nil }
    let reader = ItemStoreReader(url: storeURL(for: domainIdentifier))
    // Only a rebuilt store can hold identifiers its predecessor issued, and a
    // store that cannot be read refuses nothing: the call then fails on its own
    // way, and the system retries it.
    guard (try? reader.wasRebuilt()) == true, (try? reader.knows(identifier)) == false else {
      return nil
    }
    // The identifier belongs to the store this one replaced, and fileproviderd
    // still holds it. `noSuchItem` would make the system drop the file on disk,
    // edits included, so the call waits for the re-import instead (CONF-12).
    logger?.warning(
      "app refused an identifier from an earlier store",
      .identifier(identifier.hex)
    )
    switch request {
    case .fetchContents:
      return .failure(id: request.requestID, reason: "the item store was rebuilt")
    default:
      return .uploadFailure(
        id: request.requestID,
        reason: "the item store was rebuilt",
        code: .serverUnreachable
      )
    }
  }

  /// The item identifier a request names on its own, if any. A thumbnail call
  /// names several and answers each one itself.
  private static func namedIdentifier(in request: SocketRequest) -> ItemIdentifier? {
    switch request {
    case .fetchContents(_, _, let item), .modify(_, _, let item, _, _),
      .delete(_, _, let item, _, _), .fetchPartialContents(_, _, let item, _, _, _):
      return ItemIdentifier(hex: item)
    case .upload(_, _, let item, _, _, _, _, _, _, _, _, _, _):
      return ItemIdentifier(hex: item)
    default:
      return nil
    }
  }

  #if KUMO_DEBUG
    /// Whether the Account answers its extension requests retryably.
    public var isOffline: Bool { offline }

    /// Answers the Account's extension requests retryably, as if MEGA were
    /// unreachable, while the app keeps its Session and its store. CONF-12 uses
    /// it to leave an edit on disk that MEGA has never seen. Coming back online
    /// releases the errors and signals the working set, so the system retries
    /// what it could not do.
    public func setOffline(_ value: Bool) async {
      offline = value
      guard !value else { return }
      await fileProvider.signalErrorResolved(
        driveIdentifier: domainIdentifier, error: .serverUnreachable)
      await storeDidChange()
    }

    /// Retryable answers for every call that would reach MEGA. A cancel and the
    /// app description still answer: neither touches the store.
    private static func offlineAnswer(for request: SocketRequest) -> SocketAnswer? {
      switch request {
      case .appDescription, .cancelFetch, .cancelPartialContents, .cancelThumbnails:
        return nil
      case .fetchContents, .fetchPartialContents, .fetchThumbnails:
        return .failure(id: request.requestID, reason: "the Account is offline")
      default:
        return .uploadFailure(
          id: request.requestID,
          reason: "the Account is offline",
          code: .serverUnreachable
        )
      }
    }
  #endif
}
