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
    case .fetchContents(_, let value, _), .cancelFetch(_, let value, _):
      domain = value
    case .beginCreation(_, let value, _, _, _, _),
      .upload(_, let value, _, _, _, _, _, _):
      domain = value
    }

    guard let domain, let router = service.router(forDomain: domain, appDescription: answerText)
    else {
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
