import Foundation

/// The app's one entry point for the extension's socket requests. Every request
/// retries the Account's pending MEGA connections first (#15), so no request can
/// reach the engine without it.
public struct ExtensionRequestRouter: Sendable {
  private let engine: AccountEngine
  private let appDescription: String

  public init(engine: AccountEngine, appDescription: String) {
    self.engine = engine
    self.appDescription = appDescription
  }

  public func handle(
    _ request: SocketRequest,
    send: @escaping @Sendable (SocketProgress) -> Void
  ) async -> SocketAnswer {
    await engine.retryPendingConnections()
    switch request {
    case .appDescription(let id):
      return .appDescription(id: id, text: appDescription)
    case .fetchContents(let id, _, let item):
      guard let identifier = ItemIdentifier(hex: item) else {
        return .failure(id: id, reason: "not an item identifier")
      }
      send(.started(id: id))
      do {
        let contents = try await engine.download(item: identifier, call: id) { progress in
          send(
            .download(
              id: id,
              transferred: progress.transferred,
              total: progress.total
            ))
        }
        return .contents(id: id, path: contents.path.path, handle: contents.handle.hex)
      } catch DownloadFailure.cancelled {
        return .cancelled(id: id)
      } catch {
        return .failure(id: id, reason: String(describing: error))
      }
    case .cancelFetch(let id, _, let item):
      guard let identifier = ItemIdentifier(hex: item) else {
        return .failure(id: id, reason: "not an item identifier")
      }
      await engine.cancelDownload(item: identifier, call: id)
      return .cancelled(id: id)
    }
  }
}
