import KumoLogic

extension AppRuntime {
  /// Runs one extension request. Every request waits for the app's startup so a
  /// Drive that is still resuming answers instead of failing, and the engine's
  /// router retries MEGA's pending connections before it acts (#15).
  func handleExtensionRequest(
    _ request: SocketRequest,
    send: @escaping @Sendable (SocketMessage) -> Void,
    answerText: String,
    containerCheck: (@Sendable () -> Void)?
  ) async -> [SocketMessage] {
    await startupTask?.value
    guard let service else {
      return [.answer(.failure(id: request.requestID, reason: "no app group"))]
    }

    let domain: String?
    switch request {
    case .appDescription(let id):
      containerCheck?()
      return [.progress(.started(id: id)), .answer(.appDescription(id: id, text: answerText))]
    case .fetchContents(_, let value, _), .cancelFetch(_, let value, _),
      .fetchPartialContents(_, let value, _, _, _, _),
      .cancelPartialContents(_, let value, _),
      .fetchThumbnails(_, let value, _), .cancelThumbnails(_, let value):
      domain = value
    case .beginCreation(_, let value, _, _, _, _, _),
      .reimport(_, let value, _, _, _, _, _),
      .upload(_, let value, _, _, _, _, _, _, _, _, _, _, _),
      .modify(_, let value, _, _, _),
      .delete(_, let value, _, _, _):
      domain = value
    }

    if case .cancelThumbnails(let id, let value) = request {
      // A system cancel also ends a request still waiting for its Account,
      // before the Drive's router exists.
      service.cancelThumbnailWait(call: id, domain: value)
    }

    // A thumbnail request waits while the app starts, even before the Account's
    // engine exists: ADR-0017 answers it once Kumo can fetch, not with an error
    // Finder would keep for the file's content version.
    let router: ExtensionRequestRouter?
    if case .fetchThumbnails = request {
      guard let domain else {
        return [.answer(.failure(id: request.requestID, reason: "no Drive for ?"))]
      }
      router = await service.routerWaiting(
        forDomain: domain,
        appDescription: answerText,
        call: request.requestID
      )
    } else {
      guard let domain, let found = service.router(forDomain: domain, appDescription: answerText)
      else {
        return [
          .answer(.failure(id: request.requestID, reason: "no Drive for \(domain ?? "?")"))
        ]
      }
      router = found
    }

    guard let router else {
      return [
        .answer(.failure(id: request.requestID, reason: "no Drive for \(domain ?? "?")"))
      ]
    }
    let answer = await router.handle(request) { progress in
      send(.progress(progress))
    }
    return [.answer(answer)]
  }
}
