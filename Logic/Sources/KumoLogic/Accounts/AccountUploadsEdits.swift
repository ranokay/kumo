import Foundation

/// Content edits: the first conflict check, the staged upload, the second check
/// and the server-side copy that commits the edit (ADR-0012, ADR-0005).
extension AccountUploads {
  /// What one conflict check found for a save.
  enum ConflictCheck: Sendable, Equatable {
    case none
    /// The Mac's content already equals MEGA's current version: not a conflict,
    /// and nothing to upload (CONF-3).
    case sameContent(MegaNode)
    /// MEGA holds another writer's content version.
    case conflict(MegaNode)
  }

  /// The cloud version that is current for the item, or nil when MEGA no
  /// longer has it. With versioning on, the row's node becomes a child of the
  /// node that replaced it, so following that parent finds the current
  /// version even when the feed has not written it yet.
  func currentCloudNode(
    for row: StoredItem,
    folder: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> MegaNode? {
    if let node = try? await mega.node(row.handle) {
      var current = node
      while let parent = current.parent, let parentNode = try? await mega.node(parent),
        parentNode.kind == .file
      {
        current = parentNode
      }
      return current
    }
    // With versioning off the old node is deleted; the file keeps its name.
    let children = (try? await mega.children(of: folder)) ?? []
    return children.first { $0.kind == .file && MacName.isSame($0.name, row.name) }
  }

  /// The first and the second check (ADR-0005). Content handles only: a
  /// rename or move on either side never makes a conflict (CONF-4).
  func checkConflict(
    item: ItemIdentifier,
    base: MegaHandle?,
    stagedPath: URL,
    mega: any MegaProtocol
  ) async throws -> ConflictCheck {
    guard let base else { return .none }
    let reader = ItemStoreReader(url: storeURL)
    guard let row = try reader.item(item) else { return .none }
    let folder = try currentFolder(for: row, reader: reader)
    guard let current = try await currentCloudNode(for: row, folder: folder, mega: mega) else {
      return .none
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
      templateIdentifier: nil,
      node: cloud,
      parent: destination.parentIdentifier,
      inTrash: destination == .trash,
      own: false,
      now: clock.now
    )
    completed[item] = committed
    await callbacks.storeDidChange()
    return committed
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
    let reader = ItemStoreReader(url: storeURL)
    guard let row = try reader.item(request.item) else { throw UploadFailure.itemMissing }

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
        let committed = try await commitStaged(
          call, record: current.with(stagedHandle: handle), mega: mega)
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
        target: AccountEdits.currentDestination(row),
        createdAt: clock.now
      )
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

  /// The second check and the copy, for a staged node a call claimed.
  func commitStaged(
    _ call: Call,
    record: StagedEdit,
    mega: any MegaProtocol
  ) async throws -> StoredItem {
    #if KUMO_DEBUG
      await stopPoints?.reach(DebugStopPoints.uploadCommit)
    #endif
    guard let stagedHandle = record.stagedHandle else { throw UploadFailure.itemMissing }
    let reader = ItemStoreReader(url: storeURL)
    guard let row = try reader.item(call.item) else { throw UploadFailure.itemMissing }
    let check = try await checkConflict(
      item: call.item,
      base: call.baseHandle ?? row.handle,
      stagedPath: call.stagedPath
        ?? stagingURL.appendingPathComponent(call.item.hex),
      mega: mega
    )
    switch check {
    case .sameContent(let cloud):
      try await dropStaged(record, mega: mega)
      return try await completeSameContent(
        item: call.item, cloud: cloud, stagedPath: call.stagedPath, mega: mega)
    case .none:
      guard
        let cloud = try await currentCloudNode(
          for: row, folder: try currentFolder(for: row, reader: reader), mega: mega)
      else {
        throw UploadFailure.itemMissing
      }
      let target = try destination(of: cloud, reader: reader)
      let folder = try Self.target(target, reader: reader, storeURL: storeURL).handle
      try? ItemStoreWriter(url: storeURL).setStagedCopy(
        name: record.name, copyName: cloud.name, conflicted: false,
        target: target, cloudHandle: nil)
      return try await copyAndCommit(
        CopyPlan(
          record: record, stagedHandle: stagedHandle, cloud: cloud, folder: folder,
          target: target, name: cloud.name, conflicted: false, row: row),
        mega: mega)
    case .conflict(let cloud):
      let target = try destination(of: cloud, reader: reader)
      let folder = try Self.target(target, reader: reader, storeURL: storeURL).handle
      let names = try await takenNames(
        folder: folder, parent: target.parentIdentifier,
        extra: [row.name, call.requestName], mega: mega)
      let copyName = ConflictedCopyName.make(
        original: call.requestName, at: clock.now,
        isTaken: { candidate in names.contains { MacName.isSame($0, candidate) } })
      try? ItemStoreWriter(url: storeURL).setStagedCopy(
        name: record.name, copyName: copyName, conflicted: true,
        target: target, cloudHandle: cloud.handle)
      let hold = claims.beginHold(
        item: call.item, oldHandle: cloud.handle, parent: folder,
        name: cloud.name, kind: .file)
      cloudHolds[call.item] = hold
      let committed = try await copyAndCommit(
        CopyPlan(
          record: record, stagedHandle: stagedHandle, cloud: cloud, folder: folder,
          target: target, name: copyName, conflicted: true, row: row),
        mega: mega)
      try? ItemStoreWriter(url: storeURL).recordPendingCloudVersion(
        PendingCloudVersion(
          identifier: call.item, cloudHandle: cloud.handle,
          cloudName: cloud.name, createdAt: clock.now))
      let name = copyName
      let account = accountEmail
      let date = clock.now
      let notifier = notifier
      Task {
        await notifier.notify(.conflictedCopy(account: account, name: name, date: date))
      }
      schedulePublication(item: call.item)
      logger?.info(
        "app kept a Conflicted copy",
        .identifier(call.item.hex),
        .name(copyName)
      )
      return committed
    }
  }

  /// Copies the staged node into the item's folder under `name`. The SDK's
  /// copy resolves the file it replaces by name when it commits, so the item's
  /// own file becomes the copy's earlier Version and a Conflicted copy's free
  /// name makes a new file with no history.
  private func copyAndCommit(
    _ plan: CopyPlan,
    mega: any MegaProtocol
  ) async throws -> StoredItem {
    let record = plan.record
    let stagedHandle = plan.stagedHandle
    let cloud = plan.cloud
    let folder = plan.folder
    let target = plan.target
    let name = plan.name
    let conflicted = plan.conflicted
    let row = plan.row
    let claim = claims.begin(
      UploadClaims.Claim(
        item: record.identifier,
        generation: UUID(),
        oldHandle: row.handle,
        parent: folder,
        name: name,
        kind: .file,
        size: record.stamp.size
      ))
    do {
      let copy = try await mega.copy(stagedHandle, to: folder, as: name)
      let committed = try ItemStoreWriter(url: storeURL).commitUpload(
        identifier: record.identifier,
        templateIdentifier: nil,
        node: copy,
        parent: target.parentIdentifier,
        inTrash: target == .trash,
        conflictedCopy: conflicted,
        now: clock.now
      )
      let held = claims.end(record.identifier, generation: claim)
      let owned = Set([copy.handle, row.handle, cloud?.handle].compactMap { $0 })
      callbacks.releaseHeld(held.filter { !owned.contains($0.node.handle) })
      completed[record.identifier] = committed
      await callbacks.storeDidChange()
      try? ItemStoreWriter(url: storeURL).markStagedCommitted(name: record.name)
      do {
        try await mega.remove(stagedHandle)
        try? ItemStoreWriter(url: storeURL).deleteStagedEdit(name: record.name)
      } catch {
        // The cleanup deletes a committed record's node on the next start.
        logger?.error("app could not delete the staged node", .error(error))
      }
      return committed
    } catch {
      _ = claims.end(record.identifier, generation: claim)
      throw error
    }
  }

  /// The names in a folder by the Mac's rule, so a copy name never collides
  /// with the store's rows or with a node the feed has not delivered.
  func takenNames(
    folder: MegaHandle,
    parent: ItemIdentifier?,
    extra: [String],
    mega: any MegaProtocol
  ) async throws -> Set<String> {
    var names = Set(extra)
    for child in (try? await mega.children(of: folder)) ?? [] {
      names.insert(child.name)
    }
    let reader = ItemStoreReader(url: storeURL)
    var token: ItemPageToken?
    repeat {
      let page = try reader.page(parent: parent, after: token, limit: 500)
      for item in page.items {
        names.insert(item.name)
      }
      token = page.next
    } while token != nil
    return names
  }

  /// Stops an older save's staged node and its record. A node the transfer had
  /// not named yet is an orphan the cleanup deletes after 24 hours.
  private func supersede(_ record: StagedEdit, mega: any MegaProtocol) async {
    if let handle = record.stagedHandle {
      try? await mega.remove(handle)
    }
    try? ItemStoreWriter(url: storeURL).deleteStagedEdit(name: record.name)
  }

  /// Deletes a staged node and its record without copying it.
  func dropStaged(_ record: StagedEdit, mega: any MegaProtocol) async throws {
    if let handle = record.stagedHandle {
      try? await mega.remove(handle)
    }
    try? ItemStoreWriter(url: storeURL).deleteStagedEdit(name: record.name)
  }

  private func stagedCall(
    _ request: UploadRequest,
    row: StoredItem,
    record: StagedEdit,
    stagingFolder: MegaHandle?,
    mega: any MegaProtocol
  ) -> Call {
    Call(
      item: request.item,
      template: nil,
      targetDestination: AccountEdits.currentDestination(row),
      parentHandle: stagingFolder ?? MegaHandle(0),
      targetName: record.name,
      baseName: row.name,
      baseDestination: AccountEdits.currentDestination(row),
      kind: .file,
      stagedPath: request.stagedPath,
      stamp: record.stamp,
      oldHandle: row.handle,
      rowHandle: row.handle,
      mega: mega,
      stagedEdit: record,
      baseHandle: request.baseHandle,
      requestName: request.name,
      requestDestination: request.destination,
      renames: request.renames,
      moves: request.moves
    )
  }

  /// The plan's base, so the engine applies the Mac's rename or move on top of
  /// the copy (UPLOAD-1, MOVE-1) and never renames a Conflicted copy.
  func outcome(for call: Call, row: StoredItem) -> UploadOutcome {
    if row.conflictedCopy {
      return UploadOutcome(
        row: row, baseName: call.requestName, baseDestination: call.requestDestination)
    }
    return UploadOutcome(
      row: row, baseName: row.name,
      baseDestination: AccountEdits.currentDestination(row))
  }

  /// One reserved staging name. It never matches a real file in the SDK's
  /// upload name lookup, and a retry reuses the name its record holds.
  static func stagedName() -> String {
    "\(UUID().uuidString.lowercased()).kumo-staging"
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
