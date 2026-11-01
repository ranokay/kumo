import Synchronization

/// The engine side of an upload's store and feed notifications. The engine
/// installs the handlers once it is fully initialized, so `AccountUploads`
/// never captures a half-built engine.
final class AccountUploadCallbacks: Sendable {
  struct Handlers: Sendable {
    let storeDidChange: @Sendable () async -> Void
    let heldChanges: @Sendable ([MegaNodeChange]) -> Void
  }

  private let state = Mutex<Handlers?>(nil)

  init() {}

  func set(_ handlers: Handlers) {
    state.withLock { $0 = handlers }
  }

  func storeDidChange() async {
    let handler = state.withLock { $0?.storeDidChange }
    await handler?()
  }

  func releaseHeld(_ changes: [MegaNodeChange]) {
    guard !changes.isEmpty else { return }
    let handler = state.withLock { $0?.heldChanges }
    handler?(changes)
  }
}
