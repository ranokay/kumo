@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Synchronization

final class ManualKumoClock: KumoClock, @unchecked Sendable {
  private let lock = NSLock()
  private var current = Date(timeIntervalSince1970: 1_800_000_000)

  var now: Date {
    lock.lock()
    defer { lock.unlock() }
    return current
  }

  // The clock protocol is async; the limiter only reads `now`.
  // swiftlint:disable:next async_without_await
  func sleep(for _: TimeInterval) async throws {
  }

  func advance(by interval: TimeInterval) {
    lock.lock()
    current = current.addingTimeInterval(interval)
    lock.unlock()
  }
}

final class AppServerBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: FakeExtensionApp?

  var server: FakeExtensionApp? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }
    set {
      lock.lock()
      stored = newValue
      lock.unlock()
    }
  }
}

final class FetchExpectation: @unchecked Sendable {
  private let semaphore = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var storedURL: URL?
  private var storedItem: (any NSFileProviderItem)?
  private var storedError: (any Error)?

  var url: URL? {
    lock.lock()
    defer { lock.unlock() }
    return storedURL
  }

  var item: (any NSFileProviderItem)? {
    lock.lock()
    defer { lock.unlock() }
    return storedItem
  }

  var error: (any Error)? {
    lock.lock()
    defer { lock.unlock() }
    return storedError
  }

  func finish(url: URL?, item: (any NSFileProviderItem)?, error: (any Error)?) {
    lock.lock()
    storedURL = url
    storedItem = item
    storedError = error
    lock.unlock()
    semaphore.signal()
  }

  func wait(timeout: TimeInterval = 10) -> Bool {
    semaphore.wait(timeout: .now() + timeout) == .success
  }
}

/// A fake app on the extension's socket. It reports 38 of 76 bytes, optionally
/// holds the call until a test releases or cancels it, then answers with a
/// staged file or a committed row.
final class FakeExtensionApp: @unchecked Sendable {
  let stagedPath: URL
  let creationIdentifier: ItemIdentifier

  private struct State {
    var cancelled = false
    var contentsAnswers = 0
    var cancels = 0
    var thumbnailRequests: [[String]] = []
    var cancelledThumbnailCalls: Set<UUID> = []
    var thumbnailCancels = 0
    var creations: [RecordedCreation] = []
    var uploads: [RecordedUpload] = []
    var modifies: [RecordedModify] = []
    var deletes: [RecordedDelete] = []
  }

  private var server: ExtensionSocketServer?
  private let handle: MegaHandle
  private let holds: Bool
  private let answersFailure: Bool
  private let holdsUpload: Bool
  private let answersUploadFailure: SocketUploadFailureCode?
  private let thumbnailAnswers: [String: SocketThumbnail]
  private let holdsThumbnailCall: Bool
  private let answersDeleteFailure: SocketUploadFailureCode?
  private let gate = DispatchSemaphore(value: 0)
  private let held = DispatchSemaphore(value: 0)
  private let state = Mutex(State())

  init(
    socketURL: URL,
    staged: URL,
    handle: MegaHandle,
    holds: Bool,
    answersFailure: Bool = false,
    creationIdentifier: ItemIdentifier = ItemIdentifier(rawValue: 0xFFFF_0000_0000_0200),
    holdsUpload: Bool = false,
    answersUploadFailure: SocketUploadFailureCode? = nil,
    thumbnailAnswers: [String: SocketThumbnail] = [:],
    holdsThumbnailCall: Bool = false,
    answersDeleteFailure: SocketUploadFailureCode? = nil
  ) throws {
    self.stagedPath = staged
    self.handle = handle
    self.holds = holds
    self.answersFailure = answersFailure
    self.holdsUpload = holdsUpload
    self.answersUploadFailure = answersUploadFailure
    self.thumbnailAnswers = thumbnailAnswers
    self.holdsThumbnailCall = holdsThumbnailCall
    self.answersDeleteFailure = answersDeleteFailure
    self.creationIdentifier = creationIdentifier
    server = try ExtensionSocketServer(path: socketURL) { [weak self] message, send in
      self?.handle(message, send: send) ?? []
    }
    server?.start()
  }

  func release() {
    gate.signal()
  }

  func waitUntilHeld() -> Bool {
    held.wait(timeout: .now() + 5) == .success
  }

  var cancelledRequests: Int {
    state.withLock { $0.cancels }
  }

  var deliveredAnswers: Int {
    state.withLock { $0.contentsAnswers }
  }

  var creationRequests: [RecordedCreation] {
    state.withLock { $0.creations }
  }

  var uploadRequests: [RecordedUpload] {
    state.withLock { $0.uploads }
  }

  var thumbnailRequests: [[String]] {
    state.withLock { $0.thumbnailRequests }
  }

  var thumbnailCancels: Int {
    state.withLock { $0.thumbnailCancels }
  }

  var modifyRequests: [RecordedModify] {
    state.withLock { $0.modifies }
  }

  var deleteRequests: [RecordedDelete] {
    state.withLock { $0.deletes }
  }

  func stop() {
    server?.stop()
  }

  private func handle(
    _ message: SocketMessage,
    send: @escaping @Sendable (SocketMessage) -> Void
  ) -> [SocketMessage] {
    guard case .request(let request) = message else { return [] }
    switch request {
    case .appDescription(let id):
      return [.answer(.appDescription(id: id, text: "fake app"))]
    case .fetchContents(let id, _, _):
      return fetchContents(id: id, send: send)
    case .cancelFetch(let id, _, _):
      return cancelFetch(id: id)
    case .fetchThumbnails(let id, _, let items):
      return fetchThumbnails(id: id, items: items)
    case .cancelThumbnails(let id, _):
      return cancelThumbnails(id: id)
    case .beginCreation(let id, let domain, let template, let parent, let name, let kind):
      return beginCreation(
        id: id, domain: domain, template: template, parent: parent, name: name, kind: kind)
    case .upload(
      let id, let domain, let item, let template, let parent, let name, let kind, let path):
      return upload(
        id: id,
        domain: domain,
        item: item,
        template: template,
        parent: parent,
        name: name,
        kind: kind,
        path: path,
        send: send
      )
    case .modify(let id, let domain, let item, let parent, let name):
      return modify(id: id, domain: domain, item: item, parent: parent, name: name)
    case .delete(let id, let domain, let item, let recursive):
      return delete(id: id, domain: domain, item: item, recursive: recursive)
    }
  }

  private func fetchContents(
    id: UUID,
    send: @escaping @Sendable (SocketMessage) -> Void
  ) -> [SocketMessage] {
    if answersFailure {
      return [.answer(.failure(id: id, reason: "no MEGA"))]
    }
    send(.progress(.started(id: id)))
    send(.progress(.download(id: id, transferred: 38, total: 76)))
    if holds {
      held.signal()
      _ = gate.wait(timeout: .now() + 10)
    }
    if state.withLock({ $0.cancelled }) {
      return [.answer(.cancelled(id: id))]
    }
    send(.progress(.download(id: id, transferred: 76, total: 76)))
    state.withLock { $0.contentsAnswers += 1 }
    return [.answer(.contents(id: id, path: stagedPath.path, handle: handle.hex))]
  }

  private func cancelFetch(id: UUID) -> [SocketMessage] {
    state.withLock {
      $0.cancelled = true
      $0.cancels += 1
    }
    gate.signal()
    return [.answer(.cancelled(id: id))]
  }

  private func fetchThumbnails(id: UUID, items: [String]) -> [SocketMessage] {
    state.withLock { $0.thumbnailRequests.append(items) }
    if holdsThumbnailCall {
      held.signal()
      _ = gate.wait(timeout: .now() + 10)
    }
    if state.withLock({ $0.cancelledThumbnailCalls.contains(id) }) {
      return [.answer(.cancelled(id: id))]
    }
    let images = items.map { item in
      thumbnailAnswers[item] ?? SocketThumbnail(item: item, data: nil, failure: nil)
    }
    return [.answer(.thumbnails(id: id, images: images))]
  }

  private func cancelThumbnails(id: UUID) -> [SocketMessage] {
    state.withLock {
      _ = $0.cancelledThumbnailCalls.insert(id)
      $0.thumbnailCancels += 1
    }
    gate.signal()
    return [.answer(.cancelled(id: id))]
  }

  // The socket request's fields arrive one by one.
  // swiftlint:disable:next function_parameter_count
  private func beginCreation(
    id: UUID,
    domain: String,
    template: String,
    parent: String?,
    name: String,
    kind: String
  ) -> [SocketMessage] {
    state.withLock {
      $0.creations.append(
        RecordedCreation(
          id: id,
          domain: domain,
          template: template,
          parent: parent,
          name: name,
          kind: kind
        )
      )
    }
    return [.answer(.creationBegun(id: id, item: creationIdentifier.hex))]
  }

  // The socket request's fields arrive one by one.
  // swiftlint:disable:next function_parameter_count
  private func upload(
    id: UUID,
    domain: String,
    item: String,
    template: String?,
    parent: String?,
    name: String,
    kind: String,
    path: String?,
    send: @escaping @Sendable (SocketMessage) -> Void
  ) -> [SocketMessage] {
    state.withLock {
      $0.uploads.append(
        RecordedUpload(
          id: id,
          domain: domain,
          item: item,
          template: template,
          parent: parent,
          name: name,
          kind: kind,
          path: path
        )
      )
    }
    if let answersUploadFailure {
      return [.answer(.uploadFailure(id: id, reason: "fake app", code: answersUploadFailure))]
    }
    send(.progress(.upload(id: id, transferred: 38, total: 76)))
    if holdsUpload {
      held.signal()
      _ = gate.wait(timeout: .now() + 10)
    }
    send(.progress(.upload(id: id, transferred: 76, total: 76)))
    return [
      .answer(
        .uploaded(
          id: id,
          item: SocketItem(
            identifier: item,
            parent: parent,
            name: name,
            kind: kind,
            size: 76,
            creationDate: 1_800_000_000,
            modificationDate: 1_800_000_001,
            handle: handle.hex
          )
        )
      )
    ]
  }
}

extension FakeExtensionApp {
  private func modify(
    id: UUID,
    domain: String,
    item: String,
    parent: String?,
    name: String
  ) -> [SocketMessage] {
    state.withLock {
      $0.modifies.append(
        RecordedModify(id: id, domain: domain, item: item, parent: parent, name: name))
    }
    return [
      .answer(
        .modified(
          id: id,
          item: SocketItem(
            identifier: item,
            parent: parent.flatMap { $0 == FinderContainer.trashIdentifier ? nil : $0 },
            name: name,
            kind: "file",
            size: 76,
            creationDate: 1_800_000_000,
            modificationDate: 1_800_000_001,
            handle: handle.hex,
            inTrash: parent == FinderContainer.trashIdentifier
          )
        )
      )
    ]
  }

  private func delete(
    id: UUID,
    domain: String,
    item: String,
    recursive: Bool
  ) -> [SocketMessage] {
    state.withLock {
      $0.deletes.append(
        RecordedDelete(id: id, domain: domain, item: item, recursive: recursive))
    }
    if let answersDeleteFailure {
      return [.answer(.uploadFailure(id: id, reason: "fake app", code: answersDeleteFailure))]
    }
    return [.answer(.deleted(id: id))]
  }
}
