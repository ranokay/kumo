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
    if let refusal = await engine.refusal(for: request) {
      return refusal
    }
    switch request {
    case .appDescription(let id):
      return .appDescription(id: id, text: appDescription)
    case .fetchContents(let id, _, let item):
      return await fetchContents(id: id, item: item, send: send)
    case .cancelFetch(let id, _, let item):
      return await cancelFetch(id: id, item: item)
    case .fetchThumbnails(let id, _, let items):
      return await fetchThumbnails(id: id, items: items, send: send)
    case .cancelThumbnails(let id, _):
      return await cancelThumbnails(id: id)
    case .beginCreation(
      let id, _, let template, let parent, let name, let kind, let deletionConflicted):
      return await beginCreation(
        id: id, template: template, parent: parent, name: name, kind: kind,
        deletionConflicted: deletionConflicted, send: send)
    case .reimport(let id, _, let parent, let name, let kind, let path, let inTrash):
      return await reimport(
        id: id, parent: parent, name: name, kind: kind, path: path, inTrash: inTrash)
    case .upload:
      return await upload(request, send: send)
    case .modify(let id, _, let item, let parent, let name):
      return await modify(id: id, item: item, parent: parent, name: name)
    case .delete(let id, _, let item, let recursive, let version):
      return await delete(id: id, item: item, recursive: recursive, version: version)
    }
  }

  private func reimport(
    id: UUID,
    parent: String?,
    name: String,
    kind: String,
    path: String?,
    inTrash: Bool
  ) async -> SocketAnswer {
    do {
      let outcome = try await engine.reimport(
        parent: try Self.parent(from: parent),
        name: name,
        kind: try Self.kind(from: kind),
        stagedPath: path.map { URL(fileURLWithPath: $0) },
        inTrash: inTrash
      )
      switch outcome {
      case .newItem:
        return .reimported(id: id, item: nil, fetchContent: false)
      case .matched(let row, let fetchContent):
        return .reimported(id: id, item: SocketItem(row), fetchContent: fetchContent)
      }
    } catch {
      return Self.uploadFailure(id: id, error: error)
    }
  }

  private func fetchContents(
    id: UUID,
    item: String,
    send: @escaping @Sendable (SocketProgress) -> Void
  ) async -> SocketAnswer {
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
  }

  private func cancelFetch(id: UUID, item: String) async -> SocketAnswer {
    guard let identifier = ItemIdentifier(hex: item) else {
      return .failure(id: id, reason: "not an item identifier")
    }
    await engine.cancelDownload(item: identifier, call: id)
    return .cancelled(id: id)
  }

  private func fetchThumbnails(
    id: UUID,
    items: [String],
    send: @escaping @Sendable (SocketProgress) -> Void
  ) async -> SocketAnswer {
    send(.started(id: id))
    let identifiers = items.compactMap(ItemIdentifier.init(hex:))
    guard identifiers.count == items.count else {
      return .failure(id: id, reason: "not an item identifier")
    }
    do {
      let images = try await engine.thumbnails(items: identifiers, call: id)
      return .thumbnails(
        id: id,
        images: images.map { image in
          SocketThumbnail(
            item: image.item.hex,
            data: image.data,
            failure: image.failure
          )
        }
      )
    } catch ThumbnailFailure.cancelled {
      return .cancelled(id: id)
    } catch {
      return .failure(id: id, reason: String(describing: error))
    }
  }

  private func cancelThumbnails(id: UUID) async -> SocketAnswer {
    await engine.cancelThumbnails(call: id)
    return .cancelled(id: id)
  }

  private func beginCreation(
    id: UUID,
    template: String,
    parent: String?,
    name: String,
    kind: String,
    deletionConflicted: Bool,
    send: @escaping @Sendable (SocketProgress) -> Void
  ) async -> SocketAnswer {
    send(.started(id: id))
    do {
      let pending = try await engine.beginCreation(
        template: template,
        parent: try Self.parent(from: parent),
        name: name,
        kind: try Self.kind(from: kind),
        deletionConflicted: deletionConflicted
      )
      return .creationBegun(id: id, item: pending.identifier.hex)
    } catch {
      return Self.uploadFailure(id: id, error: error)
    }
  }

  private func upload(
    _ request: SocketRequest,
    send: @escaping @Sendable (SocketProgress) -> Void
  ) async -> SocketAnswer {
    guard
      case .upload(
        let id, _, let item, let template, let parent, let name, let renames, let moves,
        let targetParent, let targetName, let kind, let path, let version) = request
    else {
      return .failure(id: request.requestID, reason: "not an upload")
    }
    send(.started(id: id))
    let started = engine.now
    do {
      guard let identifier = ItemIdentifier(hex: item) else {
        return .uploadFailure(
          id: id, reason: "not an item identifier", code: .cannotSynchronize)
      }
      let row = try await engine.upload(
        item: identifier,
        template: template,
        parent: nil,
        name: name,
        destination: try Self.destination(from: parent),
        targetDestination: try Self.destination(from: targetParent),
        targetName: targetName,
        kind: try Self.kind(from: kind),
        stagedPath: path.map { URL(fileURLWithPath: $0) },
        baseVersion: version,
        options: .init(call: id, renames: renames, moves: moves) { progress in
          send(
            .upload(
              id: id,
              transferred: progress.transferred,
              total: progress.total
            ))
        }
      )
      return .uploaded(id: id, item: SocketItem(row))
    } catch {
      let record = ItemIdentifier(hex: item).flatMap { engine.failureRecord($0) }
      return Self.uploadFailure(
        id: id, error: error, record: record,
        recordIsFresh: record.map { $0.failedAt >= started } ?? false)
    }
  }

  /// nil is the Drive root. A malformed value throws, so it can never be
  /// mistaken for the root.
  private static func parent(from value: String?) throws -> ItemIdentifier? {
    guard let value else { return nil }
    guard let identifier = ItemIdentifier(hex: value) else {
      throw UploadFailure.invalidStagingPath
    }
    return identifier
  }

  /// The destination a `modify` request asks for. The Trash container's raw
  /// value is the only non-identifier string it accepts.
  private static func destination(from value: String?) throws -> ItemDestination {
    guard let value else { return .parent(nil) }
    if value == FinderContainer.trashIdentifier {
      return .trash
    }
    guard let identifier = ItemIdentifier(hex: value) else {
      throw UploadFailure.itemMissing
    }
    return .parent(identifier)
  }

  private static func kind(from value: String) throws -> MegaNodeKind {
    switch value {
    case "file": return .file
    case "folder": return .folder
    default: throw UploadFailure.invalidStagingPath
    }
  }

  private func modify(
    id: UUID,
    item: String,
    parent: String?,
    name: String
  ) async -> SocketAnswer {
    guard let identifier = ItemIdentifier(hex: item) else {
      return .uploadFailure(
        id: id, reason: "not an item identifier", code: .cannotSynchronize)
    }
    let started = engine.now
    do {
      let row = try await engine.changeItem(
        item: identifier,
        name: name,
        destination: try Self.destination(from: parent)
      )
      return .modified(id: id, item: SocketItem(row))
    } catch {
      let record = engine.failureRecord(identifier)
      return Self.uploadFailure(
        id: id, error: error, record: record,
        recordIsFresh: record.map { $0.failedAt >= started } ?? false)
    }
  }

  private func delete(
    id: UUID,
    item: String,
    recursive: Bool,
    version: SocketItemVersion?
  ) async -> SocketAnswer {
    guard let identifier = ItemIdentifier(hex: item) else {
      return .uploadFailure(
        id: id, reason: "not an item identifier", code: .cannotSynchronize)
    }
    let started = engine.now
    do {
      try await engine.deleteItem(
        item: identifier, recursive: recursive, version: version)
      return .deleted(id: id)
    } catch {
      let record = engine.failureRecord(identifier)
      return Self.uploadFailure(
        id: id, error: error, record: record,
        recordIsFresh: record.map { $0.failedAt >= started } ?? false)
    }
  }

  static func uploadFailure(
    id: UUID,
    error: any Error,
    record: FailedCall? = nil,
    recordIsFresh: Bool = false
  ) -> SocketAnswer {
    switch error {
    case UploadFailure.collision(let existing):
      return .collision(id: id, item: SocketItem(existing))
    case UploadFailure.noSuchItem:
      return .uploadFailure(id: id, reason: String(describing: error), code: .noSuchItem)
    case UploadFailure.deletionRejected(let item):
      return .deletionRejected(id: id, item: SocketItem(item))
    default:
      // Only a record this call wrote may answer it. An older record could
      // carry another call's final code, so the error is classified afresh
      // instead (ADR-0012).
      let mapping: TransferFailureMapping
      if recordIsFresh, let record {
        mapping = TransferFailure.mapping(for: record)
      } else {
        mapping = TransferFailure.mapping(for: error)
      }
      return .uploadFailure(id: id, reason: mapping.reason, code: mapping.code)
    }
  }
}
