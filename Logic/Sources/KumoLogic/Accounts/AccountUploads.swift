import Foundation

/// A change made on the Mac failed before MEGA took it (ADR-0012). The pending
/// row and the staged clone stay, so the system's retry can finish the work.
public enum UploadFailure: Error, Equatable, CustomStringConvertible {
  /// MEGA did not answer a content-less change within its 10 seconds, or the
  /// app could not be reached.
  case serverUnreachable
  case notSignedIn
  /// The item or its parent is not in the store, or the staged clone is gone.
  case itemMissing
  case notAFolder
  case invalidStagingPath
  /// A newer save replaced the staged clone while this run was uploading.
  case superseded

  public var description: String {
    switch self {
    case .serverUnreachable: return "MEGA did not answer the change"
    case .notSignedIn: return "the Account is not signed in"
    case .itemMissing: return "the item is not in the store"
    case .notAFolder: return "the parent is not a folder"
    case .invalidStagingPath: return "the staged file is not this item's clone"
    case .superseded: return "a newer save replaced this upload"
    }
  }
}

/// Runs one Account's uploads and keeps no queue: a call starts its upload when
/// it arrives, and the Drive's upload slots set how many run at once (ADR-0012,
/// ADR-0013).
///
/// The node feed can report an upload before its transfer finishes. Each run
/// claims its new node in `UploadClaims` before the first MEGA call, so the
/// feed holds those changes and replays them after `commitUpload` wrote the row.
/// The row and its journal entry therefore come from the upload, never from the
/// feed.
actor AccountUploads {
  /// What the staged clone was when the call arrived. An APFS clone keeps the
  /// source's modification time, and replacing the clone changes its inode, so
  /// a replayed call can tell a new save from the same content.
  struct SourceStamp: Sendable, Equatable {
    let size: Int64
    let modified: Date?
    let inode: UInt64?

    static let folder = SourceStamp(size: -1, modified: nil, inode: nil)
  }

  /// Everything one run needs. It also carries the MEGA client, so a run never
  /// reads an engine field after its caller returns.
  struct Call: Sendable {
    let item: ItemIdentifier
    let template: String?
    let parent: ItemIdentifier?
    let parentHandle: MegaHandle
    let name: String
    let kind: MegaNodeKind
    let stagedPath: URL?
    let stamp: SourceStamp
    let oldHandle: MegaHandle?
    let mega: any MegaProtocol
  }

  struct Run {
    let id: UUID
    let stamp: SourceStamp
    let task: Task<Result<StoredItem, any Error>, Never>
    var sinks: [UUID: @Sendable (MegaTransferProgress) -> Void]
  }

  /// A change without content gets this long before its call fails. The request
  /// itself carries on (ADR-0012).
  static let contentlessTimeout: TimeInterval = 10

  let storeURL: URL
  let stagingURL: URL
  let clock: any KumoClock
  private let pending: PendingWork
  private let claims: UploadClaims
  let logger: KumoLogger?
  private let callbacks: AccountUploadCallbacks
  var running: [ItemIdentifier: Run] = [:]
  /// The row a superseded call can answer with when the newer run already
  /// committed and left no run behind.
  var completed: [ItemIdentifier: StoredItem] = [:]

  init(
    storeURL: URL,
    stagingURL: URL,
    clock: any KumoClock,
    pending: PendingWork,
    claims: UploadClaims,
    logger: KumoLogger? = nil,
    callbacks: AccountUploadCallbacks
  ) {
    self.storeURL = storeURL
    self.stagingURL = stagingURL
    self.clock = clock
    self.pending = pending
    self.claims = claims
    self.logger = logger
    self.callbacks = callbacks
  }

  /// Records a creation before the extension clones its content, or returns the
  /// row already recorded for this template identifier (ADR-0003). This is the
  /// app's side of `createItem`: a replayed call finds the same identifier.
  func beginCreation(
    template: String,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind
  ) throws -> PendingUpload {
    let reader = ItemStoreReader(url: storeURL)
    try validateParent(parent, reader: reader)
    guard !name.isEmpty else { throw UploadFailure.itemMissing }
    return try ItemStoreWriter(url: storeURL).beginUpload(
      identifier: ItemIdentifier.random(),
      templateIdentifier: template,
      parent: parent,
      name: name,
      kind: kind,
      now: clock.now
    )
  }

  /// Uploads one item and completes only once MEGA has the node and the row is
  /// written. A retry of the same content attaches to a running upload; a call
  /// whose clone changed supersedes it, so a stale clone never wins.
  func upload(  // swiftlint:disable:this function_parameter_count
    item: ItemIdentifier,
    template: String?,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    stagedPath: URL?,
    call: UUID,
    mega: any MegaProtocol,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> StoredItem {
    let request = try makeCall(
      item: item,
      template: template,
      parent: parent,
      name: name,
      kind: kind,
      stagedPath: stagedPath,
      mega: mega
    )
    if var run = running[request.item], run.stamp == request.stamp {
      run.sinks[call] = progress
      running[request.item] = run
      return try await wait(
        item: request.item, call: call, kind: request.kind, progress: progress)
    }
    let run = start(request, callID: call, progress: progress)
    running[request.item] = run
    return try await wait(
      item: request.item, call: call, kind: request.kind, progress: progress)
  }

  // The socket request carries the call's fields one by one.
  // swiftlint:disable:next function_parameter_count
  private func makeCall(
    item: ItemIdentifier,
    template: String?,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    stagedPath: URL?,
    mega: any MegaProtocol
  ) throws -> Call {
    let reader = ItemStoreReader(url: storeURL)
    try validateParent(parent, reader: reader)
    let existing = try reader.item(item)
    if kind == .file, existing == nil,
      (try reader.pendingUpload(identifier: item)) == nil
    {
      throw UploadFailure.itemMissing
    }
    let parentHandle: MegaHandle
    if let parent {
      guard let row = try reader.item(parent), row.kind == .folder else {
        throw UploadFailure.notAFolder
      }
      parentHandle = row.handle
    } else {
      guard let root = try reader.rootHandle() else { throw UploadFailure.notAFolder }
      parentHandle = root
    }
    let stamp: SourceStamp
    if kind == .file {
      guard let stagedPath else { throw UploadFailure.invalidStagingPath }
      guard
        stagedPath.deletingLastPathComponent().standardizedFileURL
          == stagingURL.standardizedFileURL,
        stagedPath.lastPathComponent == item.hex
      else {
        throw UploadFailure.invalidStagingPath
      }
      stamp = try sourceStamp(for: stagedPath)
    } else {
      stamp = .folder
    }
    return Call(
      item: item,
      template: template,
      parent: parent,
      parentHandle: parentHandle,
      name: name,
      kind: kind,
      stagedPath: stagedPath,
      stamp: stamp,
      oldHandle: existing?.handle,
      mega: mega
    )
  }

  private func start(
    _ call: Call, callID: UUID, progress: @escaping @Sendable (MegaTransferProgress) -> Void
  )
    -> Run
  {
    let id = UUID()
    completed[call.item] = nil
    let claim = claims.begin(
      UploadClaims.Claim(
        item: call.item,
        generation: UUID(),
        oldHandle: call.oldHandle,
        parent: call.parentHandle,
        name: call.name,
        kind: call.kind,
        size: call.kind == .file ? call.stamp.size : nil
      ))
    let task = Task { [weak self] in
      guard let self else { return Result<StoredItem, any Error>.failure(UploadFailure.superseded) }
      return await self.perform(run: id, claim: claim, call: call)
    }
    return Run(id: id, stamp: call.stamp, task: task, sinks: [callID: progress])
  }

  private func uploadNode(run id: UUID, call: Call) async throws -> MegaNode {
    if call.kind == .folder {
      return try await call.mega.createFolder(named: call.name, in: call.parentHandle)
    }
    guard let stagedPath = call.stagedPath else {
      throw UploadFailure.invalidStagingPath
    }
    let node = try await call.mega.uploadFile(
      at: stagedPath, named: call.name, in: call.parentHandle
    ) { [weak self] value in
      Task { await self?.noteProgress(item: call.item, run: id, value: value) }
    }
    // The SDK's last tick and the finish can race; deliver one final tick
    // before the run ends so Finder's bar completes.
    noteProgress(
      item: call.item,
      run: id,
      value: MegaTransferProgress(
        transferred: node.size ?? 0,
        total: node.size ?? 0
      )
    )
    return node
  }

  private func perform(run id: UUID, claim: UUID, call: Call) async -> Result<StoredItem, any Error>
  {
    await pending.begin()
    do {
      let node = try await uploadNode(run: id, call: call)
      guard running[call.item]?.id == id else {
        await pending.end()
        return .failure(UploadFailure.superseded)
      }
      running[call.item] = nil
      let row = try ItemStoreWriter(url: storeURL).commitUpload(
        identifier: call.item,
        templateIdentifier: call.template,
        node: node,
        parent: call.parent,
        now: clock.now
      )
      if let stagedPath = call.stagedPath {
        try? FileManager.default.removeItem(at: stagedPath)
      }
      completed[call.item] = row
      await callbacks.storeDidChange()
      let held = claims.end(call.item, generation: claim)
      await pending.end()
      callbacks.releaseHeld(held)
      logger?.info(
        "app uploaded an item",
        .identifier(call.item.hex),
        .identifier(node.handle.hex),
        .count(Int(node.size ?? 0))
      )
      return .success(row)
    } catch {
      if running[call.item]?.id == id {
        running[call.item] = nil
      }
      let held = claims.end(call.item, generation: claim)
      await pending.end()
      callbacks.releaseHeld(held)
      logger?.error(
        "app upload failed",
        .identifier(call.item.hex),
        .error(error)
      )
      return .failure(error)
    }
  }
}
