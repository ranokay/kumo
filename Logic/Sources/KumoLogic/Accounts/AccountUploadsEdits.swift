import Foundation

/// Content edits: the first conflict check, the staged upload, the second check
/// and the server-side copy that commits the edit (ADR-0012, ADR-0005).
extension AccountUploads {
  /// What one conflict check found for a save.
  enum ConflictCheck: Sendable, Equatable {
    case none
    /// The item, or the node MEGA holds for it, is gone: nothing can become
    /// its new Version, so the save answers `noSuchItem` and the system
    /// re-creates the local edit (ADR-0005, CONF-7).
    case missing
    /// The Mac's content already equals MEGA's current version: not a conflict,
    /// and nothing to upload (CONF-3).
    case sameContent(MegaNode)
    /// MEGA holds another writer's content version.
    case conflict(MegaNode)
  }

  /// The cloud version that is current for the item, or nil when MEGA no
  /// longer has it. With versioning on, the row's node becomes a child of the
  /// node that replaced it, so following that parent finds the current
  /// version even when the feed has not written it yet. A lookup that fails
  /// for any reason but a missing node is thrown: a transient error must never
  /// read as a permanent deletion (CONF-7).
  func currentCloudNode(
    for row: StoredItem,
    folder: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> MegaNode? {
    do {
      var current = try await mega.node(row.handle)
      while let parent = current.parent {
        let parentNode: MegaNode
        do {
          parentNode = try await mega.node(parent)
        } catch MegaError.nodeNotFound {
          // The chain is broken; the node found so far is the newest one.
          break
        }
        guard parentNode.kind == .file else { break }
        current = parentNode
      }
      return current
    } catch MegaError.nodeNotFound {
      // With versioning off the old node is deleted; the file keeps its name.
      let children = try await mega.children(of: folder)
      return children.first { $0.kind == .file && MacName.isSame($0.name, row.name) }
    }
  }

  /// The first and the second check (ADR-0005). Content handles only: a
  /// rename or move on either side never makes a conflict (CONF-4).
  func checkConflict(
    item: ItemIdentifier,
    base: MegaHandle?,
    stagedPath: URL,
    mega: any MegaProtocol
  ) async throws -> ConflictCheck {
    let reader = ItemStoreReader(url: storeURL)
    // A row or node MEGA deleted forever cannot take a new Version, whatever
    // the base is: the save has nothing to replace (CONF-7).
    guard let row = try reader.item(item) else { return .missing }
    let folder = try currentFolder(for: row, reader: reader)
    guard let current = try await currentCloudNode(for: row, folder: folder, mega: mega) else {
      return .missing
    }
    guard let base else {
      // A re-import has no base version (ADR-0005, CONF-12). The engine already
      // put the file's fingerprint against the Version chain and sends only an
      // edit here, so the Mac's bytes are its own Version: the existing conflict
      // path keeps them as a Conflicted copy.
      return .conflict(current)
    }
    if current.handle == base { return .none }
    // The current version came from Kumo's own upload of this item, so a save
    // whose base is older is a newer save, not a conflict.
    if (try? reader.isOwnVersion(identifier: item, handle: current.handle)) == true {
      return .none
    }
    if claims.matches(node: current, item: item) { return .none }
    if let marker = try? reader.unclaimedUpload(identifier: item),
      marker.node.handle == current.handle
    {
      return .none
    }
    // The Mac's saved bytes already are MEGA's current version (CONF-3).
    if let fingerprint = current.fingerprint,
      let local = try? await mega.fingerprint(of: stagedPath),
      local == fingerprint
    {
      return .sameContent(current)
    }
    return .conflict(current)
  }

  /// The item's current folder handle: its row's parent, the bin, or the root.
  func currentFolder(for row: StoredItem, reader: ItemStoreReader) throws -> MegaHandle {
    try Self.target(
      AccountEdits.currentDestination(row), reader: reader, storeURL: storeURL
    ).handle
  }

  /// The destination a cloud node's current parent names in the store.
  func destination(of node: MegaNode, reader: ItemStoreReader) throws -> ItemDestination {
    if let parent = node.parent {
      if parent == (try? reader.rubbishHandle()) {
        return .trash
      }
      if let folder = try? reader.item(handle: parent), folder.kind == .folder {
        return .parent(folder.identifier)
      }
      if parent == (try? reader.rootHandle()) {
        return .parent(nil)
      }
    }
    return .parent(nil)
  }

  /// The Mac's content already equals MEGA's current version: answer its row
  /// and upload nothing. A stale row is brought up to the current node.
  func completeSameContent(
    item: ItemIdentifier,
    cloud: MegaNode,
    stagedPath: URL?,
    mega _: any MegaProtocol
  ) async throws -> StoredItem {
    if let stagedPath {
      try? FileManager.default.removeItem(at: stagedPath)
    }
    let reader = ItemStoreReader(url: storeURL)
    guard let row = try reader.item(item) else { throw UploadFailure.itemMissing }
    if row.handle == cloud.handle {
      return row
    }
    let destination = try destination(of: cloud, reader: reader)
    let committed = try ItemStoreWriter(url: storeURL).commitUpload(
      identifier: item,
      node: cloud,
      parent: destination.parentIdentifier,
      commit: .init(inTrash: destination == .trash, own: false),
      now: clock.now
    )
    completed[item] = committed
    await callbacks.storeDidChange()
    return committed
  }

  /// The folder a creation uploads into. The pending row already names it, so
  /// a call naming the folder Finder had when it issued the create still lands
  /// in the folder the restore adopted, even though that folder's identifier
  /// is the second writer's (ADR-0005, CONF-7).
  static func creationDestination(
    _ request: UploadRequest,
    reader: ItemStoreReader
  ) throws -> ItemDestination {
    guard case .parent(let parent) = request.targetDestination, let parent,
      try reader.item(parent) == nil,
      let recorded = try reader.pendingUpload(identifier: request.item)?.parent
    else {
      return request.targetDestination
    }
    return .parent(recorded)
  }

  /// The row the save replaces. A file MEGA deleted forever has none: the
  /// staged record an earlier attempt left is dropped and the call answers
  /// `noSuchItem`, so the system re-creates the local edit (CONF-7).
  private func savedRow(
    _ item: ItemIdentifier,
    reader: ItemStoreReader,
    mega: any MegaProtocol
  ) async throws -> StoredItem {
    guard let row = try reader.item(item) else {
      await discardStagedEdit(item: item, mega: mega)
      throw UploadFailure.noSuchItem
    }
    return row
  }

  // MARK: The staged flow

  /// One copy that commits a staged edit.
  struct CopyPlan: Sendable {
    let record: StagedEdit
    let stagedHandle: MegaHandle
    let cloud: MegaNode?
    let folder: MegaHandle
    let target: ItemDestination
    let name: String
    let conflicted: Bool
    let row: StoredItem
    /// The cloud version a conflict keeps, written with the copy's row.
    let pendingCloud: PendingCloudVersion?
    /// A copy a crashed attempt already made, which this attempt commits
    /// instead of copying again.
    let adopted: MegaNode?
  }

  /// One content edit's upload: stage the clone, check again, copy the staged
  /// node into the item's folder, and commit the row (ADR-0012).
  func uploadEdit(
    _ request: UploadRequest,
    mega: any MegaProtocol,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> UploadOutcome {
    guard let stagedPath = request.stagedPath else { throw UploadFailure.invalidStagingPath }
    guard
      stagedPath.deletingLastPathComponent().standardizedFileURL
        == stagingURL.standardizedFileURL,
      stagedPath.lastPathComponent == request.item.hex
    else {
      throw UploadFailure.invalidStagingPath
    }
    let stamp = try sourceStamp(stagedPath)
    // A copy an older call is still committing must finish first: its row and
    // this save's row are the same item.
    await awaitCommit(request.item)
    await waitForPackageBuild(containing: request.item)
    // A row a build placed belongs to the save that build took over. A newer
    // call reads the row itself instead of answering with it.
    _ = placedPackageRow(for: request.item)
    committedConflict.remove(request.item)
    let reader = ItemStoreReader(url: storeURL)
    let row = try await savedRow(request.item, reader: reader, mega: mega)

    var existing = try reader.stagedEdit(identifier: request.item)

    // A transfer of the same content still running (an SDK-resumed one
    // included) is this call's own: attach instead of starting another.
    if var run = running[request.item], run.stamp == stamp {
      run.sinks[request.call] = progress
      running[request.item] = run
      let record =
        existing
        ?? StagedEdit(
          identifier: request.item, name: run.name, stamp: stamp,
          createdAt: clock.now)
      let call = stagedCall(
        request, row: row, record: record, stagingFolder: nil, mega: mega)
      let committed = try await wait(
        item: request.item, call: request.call, kind: .file, mega: mega, progress: progress)
      return outcome(for: call, row: committed)
    }
    if let current = existing {
      if current.matches(stamp), let handle = current.stagedHandle {
        // A staged node the last attempt left is the same content: claim it.
        let call = stagedCall(
          request, row: row, record: current.with(stagedHandle: handle),
          stagingFolder: nil, mega: mega)
        let committed = try await commitRegistered(request.item) {
          try await commitStaged(
            call, record: current.with(stagedHandle: handle), mega: mega)
        }
        return outcome(for: call, row: committed)
      }
      if !current.matches(stamp) {
        await supersede(current, mega: mega)
        existing = nil
      }
    }

    let folder = try await staging.ensure(mega: mega)
    let record =
      existing
      ?? StagedEdit(
        identifier: request.item,
        name: Self.stagedName(),
        stamp: stamp,
        createdAt: clock.now
      ).with(target: AccountEdits.currentDestination(row))
    try ItemStoreWriter(url: storeURL).beginStagedEdit(record)
    let call = stagedCall(request, row: row, record: record, stagingFolder: folder, mega: mega)
    let older = running[request.item]
    running[request.item] = nil
    if let older {
      resume(older.waiters, result: .failure(UploadFailure.superseded))
    }
    let release = older.map { old in
      Task {
        if !old.isResumed {
          old.task.cancel()
        }
        if let token = old.token {
          await old.mega.cancelUpload(as: token)
        } else if let path = old.path {
          await old.mega.cancelActiveUpload(at: path)
        }
        _ = await old.task.value
      }
    }
    let run = start(call, callID: request.call, progress: progress, after: release)
    running[request.item] = run
    let committed = try await wait(
      item: request.item, call: request.call, kind: .file, mega: mega, progress: progress)
    return outcome(for: call, row: committed)
  }

  #if KUMO_DEBUG
    func setStopPoints(_ points: DebugStopPoints) {
      stopPoints = points
    }

    func armStopPoint(_ point: String) {
      stopPoints?.arm(point)
    }

    func waitForStopPoint(_ point: String, timeout: TimeInterval) async -> Bool {
      await stopPoints?.waitUntilReached(point, timeout: timeout) ?? false
    }

    func releaseStopPoint(_ point: String) {
      stopPoints?.release(point)
    }
  #endif

  /// The content handle a `baseVersion` names.
  static func contentHandle(_ version: SocketItemVersion) -> MegaHandle? {
    guard let text = String(data: version.content, encoding: .utf8) else { return nil }
    return MegaHandle(hex: text)
  }
}
