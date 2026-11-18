@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Synchronization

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

// Its one body keeps every request the extension can send beside the shared
// hold state, which splitting by message would spread across files.
// swiftlint:disable type_body_length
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
    var partialRequests: [RecordedPartial] = []
    var cancelledPartials: Set<UUID> = []
    var partialCancels = 0
    var creations: [RecordedCreation] = []
    var reimports: [RecordedReimport] = []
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
  private let answersCollision: SocketItem?
  private let thumbnailAnswers: [String: SocketThumbnail]
  private let holdsThumbnailCall: Bool
  private let answersDeleteFailure: SocketUploadFailureCode?
  private let answersDeletionRejectedItem: SocketItem?
  private let reimportItem: SocketItem?
  private let reimportFetchesContent: Bool
  private let gate = DispatchSemaphore(value: 0)
  private let held = DispatchSemaphore(value: 0)
  private let state = Mutex(State())

  init(
    socketURL: URL,
    staged: URL,
    handle: MegaHandle,
    options: FakeExtensionOptions,
    thumbnails: FakeThumbnailOptions = FakeThumbnailOptions()
  ) throws {
    self.stagedPath = staged
    self.handle = handle
    self.holds = options.holds
    self.answersFailure = options.answersFailure
    self.holdsUpload = options.holdsUpload
    self.answersUploadFailure = options.answersUploadFailure
    self.answersCollision = options.answersCollision
    self.thumbnailAnswers = thumbnails.answers
    self.holdsThumbnailCall = thumbnails.holdsCall
    self.answersDeleteFailure = options.answersDeleteFailure
    self.answersDeletionRejectedItem = options.answersDeletionRejectedItem
    self.reimportItem = options.reimportItem
    self.reimportFetchesContent = options.reimportFetchesContent
    self.creationIdentifier = options.creationIdentifier
    server = try ExtensionSocketServer(path: socketURL) { [weak self] message, send in
      self?.handle(message, send: send) ?? []
    }
    server?.start()
  }

  convenience init(socketURL: URL, staged: URL, handle: MegaHandle, holds: Bool) throws {
    try self.init(
      socketURL: socketURL,
      staged: staged,
      handle: handle,
      options: FakeExtensionOptions(holds: holds)
    )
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

  var reimportRequests: [RecordedReimport] {
    state.withLock { $0.reimports }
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

  var partialRequests: [RecordedPartial] {
    state.withLock { $0.partialRequests }
  }

  var partialCancels: Int {
    state.withLock { $0.partialCancels }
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
    case .fetchPartialContents(let id, _, let item, let offset, let length, let alignment):
      return fetchPartialContents(
        id: id, item: item, offset: offset, length: length, alignment: alignment)
    case .cancelPartialContents(let id, _, _):
      return cancelPartialContents(id: id)
    case .fetchThumbnails(let id, _, let items):
      return fetchThumbnails(id: id, items: items)
    case .cancelThumbnails(let id, _):
      return cancelThumbnails(id: id)
    case .beginCreation(
      let id, let domain, let template, let parent, let name, let kind, let deletionConflicted):
      return beginCreation(
        id: id, domain: domain, template: template, parent: parent, name: name, kind: kind,
        deletionConflicted: deletionConflicted)
    case .reimport(let id, _, let parent, let name, let kind, let path, _):
      return reimport(id: id, parent: parent, name: name, kind: kind, path: path)
    case .upload:
      return upload(request, send: send)
    case .modify(let id, let domain, let item, let parent, let name):
      return modify(id: id, domain: domain, item: item, parent: parent, name: name)
    case .delete(let id, let domain, let item, let recursive, _):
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

  private func fetchPartialContents(
    id: UUID,
    item: String,
    offset: Int64,
    length: Int64,
    alignment: Int64
  ) -> [SocketMessage] {
    state.withLock {
      $0.partialRequests.append(
        RecordedPartial(
          id: id, item: item, offset: offset, length: length, alignment: alignment))
    }
    if answersFailure {
      return [.answer(.failure(id: id, reason: "no MEGA"))]
    }
    if holds {
      held.signal()
      _ = gate.wait(timeout: .now() + 10)
    }
    if state.withLock({ $0.cancelledPartials.contains(id) }) {
      return [.answer(.cancelled(id: id))]
    }
    return [
      .answer(
        .partialContents(
          id: id,
          path: stagedPath.path,
          offset: offset,
          length: length,
          handle: handle.hex
        ))
    ]
  }

  private func cancelPartialContents(id: UUID) -> [SocketMessage] {
    state.withLock {
      _ = $0.cancelledPartials.insert(id)
      $0.partialCancels += 1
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

  private func beginCreation(
    id: UUID,
    domain: String,
    template: String,
    parent: String?,
    name: String,
    kind: String,
    deletionConflicted: Bool
  ) -> [SocketMessage] {
    state.withLock {
      $0.creations.append(
        RecordedCreation(
          id: id,
          domain: domain,
          template: template,
          parent: parent,
          name: name,
          kind: kind,
          deletionConflicted: deletionConflicted
        )
      )
    }
    return [.answer(.creationBegun(id: id, item: creationIdentifier.hex))]
  }

  private func reimport(
    id: UUID,
    parent: String?,
    name: String,
    kind: String,
    path: String?
  ) -> [SocketMessage] {
    state.withLock {
      $0.reimports.append(
        RecordedReimport(
          id: id, domain: "", parent: parent, name: name, kind: kind, path: path))
    }
    guard let reimportItem else {
      return [.answer(.reimported(id: id, item: nil, fetchContent: false))]
    }
    return [
      .answer(
        .reimported(id: id, item: reimportItem, fetchContent: reimportFetchesContent))
    ]
  }

  private func upload(
    _ request: SocketRequest,
    send: @escaping @Sendable (SocketMessage) -> Void
  ) -> [SocketMessage] {
    guard
      case .upload(
        let id, let domain, let item, let template, let parent, let name, let renames,
        let moves, let targetParent, let targetName, let kind, let path, let version) = request
    else {
      return []
    }
    state.withLock {
      $0.uploads.append(
        RecordedUpload(
          id: id,
          domain: domain,
          item: item,
          template: template,
          parent: parent,
          name: name,
          renames: renames,
          moves: moves,
          targetParent: targetParent,
          targetName: targetName,
          kind: kind,
          path: path,
          version: version
        )
      )
    }
    if let answersCollision {
      return [.answer(.collision(id: id, item: answersCollision))]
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
            name: name,
            kind: kind,
            handle: handle.hex,
            metadata: SocketItemMetadata(
              parent: parent,
              size: 76,
              creationDate: 1_800_000_000,
              modificationDate: 1_800_000_001
            )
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
            name: name,
            kind: "file",
            handle: handle.hex,
            metadata: SocketItemMetadata(
              parent: parent.flatMap { $0 == FinderContainer.trashIdentifier ? nil : $0 },
              size: 76,
              creationDate: 1_800_000_000,
              modificationDate: 1_800_000_001,
              inTrash: parent == FinderContainer.trashIdentifier
            )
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
    if let answersDeletionRejectedItem {
      return [.answer(.deletionRejected(id: id, item: answersDeletionRejectedItem))]
    }
    return [.answer(.deleted(id: id))]
  }
}

// swiftlint:enable type_body_length
