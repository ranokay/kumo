// The edit queue and its per-item serialization stay together so their ordering
// rules are visible in one place.
// swiftlint:disable file_length

import Foundation

/// Where a change without content puts an item: one of the Account's folders,
/// or MEGA's Rubbish Bin, which Finder shows as the Trash (ADR-0005).
public enum ItemDestination: Sendable, Equatable {
  /// nil is the Cloud Drive root.
  case parent(ItemIdentifier?)
  case trash
}

/// Runs the Account's changes without content: renames, moves, moves to the
/// Trash and out of it, and permanent deletes inside the Trash (ADR-0005,
/// ADR-0012). Each call completes only once MEGA has the change and the store
/// holds MEGA's answer; one MEGA hasn't answered within ten seconds fails its
/// call with `serverUnreachable` while the request carries on (ADR-0012).
///
/// A newer change for the same item waits for the older one so the two reach
/// MEGA in the order the Mac asked for them.
actor AccountEdits {
  private struct Run: Sendable {
    let id: UUID
    let name: String
    let destination: ItemDestination
    let task: Task<Result<StoredItem, any Error>, Never>
  }

  /// One change's inputs, so a run and its task never read a stale field.
  private struct Call: Sendable {
    let item: ItemIdentifier
    let row: StoredItem
    let name: String
    let destination: ItemDestination
    let mega: any MegaProtocol
  }

  /// A delete that owns the item until its MEGA request and store update finish.
  /// A retry joins the task instead of sending a second remove.
  private struct DeleteRun: Sendable {
    let id: UUID
    let task: Task<Void, any Error>
  }

  private struct ChangeOptions: Sendable {
    let allowArmedEdit: Bool
    let awaitDelete: Bool
  }

  #if KUMO_DEBUG
    /// A Kumo Dev-only rewrite of the next change's answer, for UPLOAD-1 and
    /// UPLOAD-2: the app applies another name or parent on MEGA and returns
    /// it, so a live test can see whether Finder follows the answer on disk.
    struct ArmedEdit: Sendable, Equatable {
      let name: String?
      let parent: ItemIdentifier?
    }
  #endif

  let storeURL: URL
  let clock: any KumoClock
  let pending: PendingWork
  let logger: KumoLogger?
  let callbacks: AccountWriteCallbacks
  let uploads: AccountUploads
  private var running: [ItemIdentifier: Run] = [:]
  private var deleting: [ItemIdentifier: DeleteRun] = [:]
  private var queuedChanges: [ItemIdentifier: Int] = [:]
  #if KUMO_DEBUG
    var armed: [ItemIdentifier: ArmedEdit] = [:]
  #endif

  init(
    storeURL: URL,
    clock: any KumoClock,
    pending: PendingWork,
    logger: KumoLogger?,
    uploads: AccountUploads,
    callbacks: AccountWriteCallbacks
  ) {
    self.storeURL = storeURL
    self.clock = clock
    self.pending = pending
    self.logger = logger
    self.uploads = uploads
    self.callbacks = callbacks
  }

  /// Renames the item, moves it to `destination`, or both, and answers with
  /// MEGA's resulting row. A call that changes nothing answers the row as it
  /// stands.
  func change(
    item: ItemIdentifier,
    name: String,
    destination: ItemDestination,
    mega: any MegaProtocol,
    allowArmedEdit: Bool = true,
    awaitDelete: Bool = true
  ) async throws -> StoredItem {
    // One ten-second limit covers the whole change: the wait for a running
    // upload, any older change for the item, and its own MEGA request. The work
    // itself carries on when the call fails (ADR-0012).
    let task = Task { [weak self] in
      guard let self else { throw UploadFailure.superseded }
      return try await self.performChange(
        item: item, name: name, destination: destination, mega: mega,
        options: ChangeOptions(
          allowArmedEdit: allowArmedEdit, awaitDelete: awaitDelete))
    }
    do {
      try await CompletionRace.wait(
        timeout: AccountUploads.contentlessTimeout,
        clock: clock
      ) {
        _ = try await task.value
      }
    } catch CompletionRace.Failure.timedOut {
      logger?.warning("app edit call timed out", .identifier(item.hex))
      throw UploadFailure.serverUnreachable
    }
    return try await task.value
  }

  /// The work behind one change call, after the caller's ten-second race has
  /// started. The upload wait is inside it so a slow upload cannot push the
  /// deadline out (ADR-0012).
  private func performChange(
    item: ItemIdentifier,
    name: String,
    destination: ItemDestination,
    mega: any MegaProtocol,
    options: ChangeOptions
  ) async throws -> StoredItem {
    await uploads.awaitRunning(item)
    let reader = ItemStoreReader(url: storeURL)
    guard let row = try reader.item(item) else { throw UploadFailure.noSuchItem }
    var name = name
    var destination = destination
    #if KUMO_DEBUG
      if options.allowArmedEdit, let armed = takeArmed(item) {
        if let armedName = armed.name, !armedName.isEmpty {
          name = armedName
        }
        if let parent = armed.parent {
          destination = .parent(parent)
        }
      }
    #endif
    if running[item] == nil, !(options.awaitDelete && deleting[item] != nil),
      MacName.bytesEqual(row.name, name), destination == Self.currentDestination(row)
    {
      return row
    }
    return try await serializedChange(
      item: item, name: name, destination: destination, mega: mega,
      awaitDelete: options.awaitDelete)
  }

  #if KUMO_DEBUG
    func arm(_ edit: ArmedEdit, for item: ItemIdentifier) {
      armed[item] = edit
    }

    private func takeArmed(_ item: ItemIdentifier) -> ArmedEdit? {
      armed.removeValue(forKey: item)
    }
  #endif

  private func start(
    item: ItemIdentifier,
    row: StoredItem,
    name: String,
    destination: ItemDestination,
    mega: any MegaProtocol
  ) -> Run {
    let id = UUID()
    let call = Call(
      item: item, row: row, name: name, destination: destination, mega: mega)
    let task = Task { [weak self] in
      guard let self else {
        return Result<StoredItem, any Error>.failure(UploadFailure.superseded)
      }
      return await self.perform(id: id, call)
    }
    return Run(id: id, name: name, destination: destination, task: task)
  }

  private func perform(
    id: UUID,
    _ call: Call
  ) async -> Result<StoredItem, any Error> {
    await pending.begin()
    do {
      let applied = try await apply(call)
      guard let completed = applied.node else {
        // The row already had the name and parent the destination asks for.
        guard let stored = try ItemStoreReader(url: storeURL).item(call.item) else {
          throw UploadFailure.noSuchItem
        }
        finish(id, call: call)
        await pending.end()
        return .success(stored)
      }
      guard
        let stored = try ItemStoreWriter(url: storeURL).commitItemChange(
          identifier: call.item,
          node: completed,
          parent: applied.target.parent,
          inTrash: applied.target.inTrash
        )
      else {
        throw UploadFailure.noSuchItem
      }
      finish(id, call: call)
      await callbacks.storeDidChange()
      await pending.end()
      logger?.info(
        "app changed an item",
        .identifier(call.item.hex),
        .identifier(completed.handle.hex),
        .flag(applied.target.inTrash)
      )
      return .success(stored)
    } catch {
      finish(id, call: call)
      await pending.end()
      logger?.error("app change failed", .identifier(call.item.hex), .error(error))
      return .failure(error)
    }
  }

  /// Applies the rename and the move on MEGA, in that order, and reports the
  /// node MEGA answered with and the target the row should take. nil means the
  /// row already had the name and parent the call asks for.
  private func apply(_ call: Call) async throws -> (node: MegaNode?, target: Target) {
    let reader = ItemStoreReader(url: storeURL)
    let rootHandle = try reader.rootHandle()
    let rubbishHandle = try reader.rubbishHandle()
    var target = try Self.target(
      call.destination, reader: reader, rootHandle: rootHandle, rubbishHandle: rubbishHandle)
    var node: MegaNode?
    if !MacName.bytesEqual(call.name, call.row.name) {
      node = try await call.mega.rename(call.row.handle, to: call.name)
    }
    let currentParent = try Self.currentParentHandle(
      call.row, reader: reader, rootHandle: rootHandle, rubbishHandle: rubbishHandle)
    var cycle = false
    if let currentParent, target.handle != currentParent,
      Self.wouldCycle(call.item, into: target, reader: reader)
    {
      // MEGA wins a move cycle: the Mac's rename still applies, and the row
      // keeps the parent MEGA has so Finder puts the item back there
      // (ADR-0005).
      cycle = true
      logger?.warning("app move would make a cycle", .identifier(call.item.hex))
      target = Target(
        handle: currentParent, parent: call.row.parent, inTrash: call.row.inTrash)
    }
    if !cycle, target.handle != currentParent {
      node = try await call.mega.move(call.row.handle, to: target.handle)
    }
    return (node, target)
  }

  private func finish(_ id: UUID, call: Call) {
    if running[call.item]?.id == id {
      running[call.item] = nil
    }
  }

  /// Removes the item for good and forgets its rows. The caller owns the
  /// per-item delete registration, so this never runs twice for one item.
  private func performDelete(
    item: ItemIdentifier,
    row: StoredItem,
    mega: any MegaProtocol
  ) async throws {
    await pending.begin()
    do {
      try await mega.remove(row.handle)
      _ = try ItemStoreWriter(url: storeURL).deleteItemRows(
        identifier: item, now: clock.now)
      await callbacks.storeDidChange()
      await pending.end()
      logger?.info("app deleted an item for good", .identifier(item.hex))
    } catch {
      await pending.end()
      logger?.error("app delete failed", .identifier(item.hex), .error(error))
      throw error
    }
  }

  /// The number of changes waiting behind an older change for one item. Tests
  /// use it to wait for a queued call instead of sleeping.
  func queuedChangeCount(for item: ItemIdentifier) -> Int {
    queuedChanges[item] ?? 0
  }
}

extension AccountEdits {
  /// Applies the change once every older change for the item has finished, and
  /// re-reads `running[item]` after each wait so one item never has two MEGA
  /// changes in flight. A call whose name and destination match a running or
  /// finished change joins it.
  private func serializedChange(
    item: ItemIdentifier,
    name: String,
    destination requestedDestination: ItemDestination,
    mega: any MegaProtocol,
    awaitDelete: Bool
  ) async throws -> StoredItem {
    while true {
      if awaitDelete, let delete = deleting[item] {
        // Only the delete's completion matters here; the next pass reads the
        // store and either finds the item or reports it missing.
        _ = try? await delete.task.value
        continue
      }
      if let run = running[item] {
        if MacName.bytesEqual(run.name, name), run.destination == requestedDestination {
          return try await Self.stored(from: await run.task.value)
        }
        queuedChanges[item, default: 0] += 1
        logger?.debug(
          "app change queued",
          .identifier(item.hex),
          .count(queuedChangeCount(for: item))
        )
        _ = await run.task.value
        queuedChanges[item, default: 0] -= 1
        continue
      }
      let reader = ItemStoreReader(url: storeURL)
      guard let current = try reader.item(item) else {
        throw UploadFailure.noSuchItem
      }
      let destination = try await restoreDestination(
        requestedDestination, reader: reader, mega: mega)
      if MacName.bytesEqual(current.name, name), destination == Self.currentDestination(current) {
        return current
      }
      try await refuseNameClash(
        item: item, name: name, destination: destination, mega: mega)
      // Both checks suspend, so another call for this item may have started a
      // run or changed the row meanwhile. Joining it, or starting from a fresh
      // row, happens in one actor step.
      if running[item] != nil {
        continue
      }
      guard let fresh = try reader.item(item) else {
        throw UploadFailure.noSuchItem
      }
      let run = start(
        item: item, row: fresh, name: name, destination: destination, mega: mega)
      running[item] = run
      return try await Self.stored(from: await run.task.value)
    }
  }

  /// Puts back a destination folder MEGA deleted, from the path its tombstone
  /// remembers, and answers the destination the change should use. A folder a
  /// second writer already made at that path is adopted through the row it
  /// already has, so the move reaches it and no second row appears (ADR-0005,
  /// CONF-7).
  private func restoreDestination(
    _ destination: ItemDestination,
    reader: ItemStoreReader,
    mega: any MegaProtocol
  ) async throws -> ItemDestination {
    guard case .parent(let parent) = destination, let parent else { return destination }
    guard try reader.item(parent) == nil else { return destination }
    guard
      let restored = try await AccountRemovedItems.restoreFolder(
        parent, storeURL: storeURL, mega: mega, now: clock.now)
    else {
      return destination
    }
    await callbacks.storeDidChange()
    return .parent(restored.identifier)
  }

  /// The same-name check a content-less rename, move or Put Back runs before it
  /// changes MEGA (ADR-0005). The Trash is not a folder, so trashing and `rm`
  /// are never refused because the Rubbish Bin holds the name (MOVE-2, MOVE-3).
  private func refuseNameClash(
    item: ItemIdentifier,
    name: String,
    destination: ItemDestination,
    mega: any MegaProtocol
  ) async throws {
    guard case .parent = destination else { return }
    let reader = ItemStoreReader(url: storeURL)
    let target = try Self.target(
      destination,
      reader: reader,
      rootHandle: try reader.rootHandle(),
      rubbishHandle: try reader.rubbishHandle()
    )
    let lookup = try await uploads.clashingItem(
      named: name,
      in: target.handle,
      parent: target.parent,
      excluding: item,
      mega: mega
    )
    switch lookup {
    case .none, .own:
      return
    case .settling:
      throw UploadFailure.busy
    case .taken(let match):
      if match.adopted {
        await callbacks.storeDidChange()
      }
      throw UploadFailure.collision(match.item)
    }
  }

  /// Deletes the item. One outside the Rubbish Bin moves there and comes back
  /// through the working set as a Trash item; one already in the bin is
  /// deleted for good (ADR-0005). The ten-second limit covers any older change
  /// for the item it queues behind and the delete itself (ADR-0012).
  func delete(
    item: ItemIdentifier,
    recursive: Bool,
    version: SocketItemVersion? = nil,
    mega: any MegaProtocol
  ) async throws {
    let run: DeleteRun
    if let existing = deleting[item] {
      // A retry after a timeout joins the delete that is still in flight. It
      // must not turn a move to the Trash into a permanent removal.
      run = existing
    } else {
      let id = UUID()
      let task = Task { [weak self] in
        guard let self else { throw UploadFailure.superseded }
        await self.uploads.awaitRunning(item)
        try await self.serializedDelete(
          id: id, item: item, recursive: recursive, version: version, mega: mega)
      }
      run = DeleteRun(id: id, task: task)
      deleting[item] = run
    }
    do {
      try await CompletionRace.wait(
        timeout: AccountUploads.contentlessTimeout,
        clock: clock
      ) {
        try await run.task.value
      }
    } catch CompletionRace.Failure.timedOut {
      logger?.warning("app delete call timed out", .identifier(item.hex))
      throw UploadFailure.serverUnreachable
    }
    try await run.task.value
  }

  /// Deletes the item once no change for it is in flight. The task stays in
  /// `deleting` until this finishes, timeout or not, so a retry joins it and a
  /// change waits for it.
  private func serializedDelete(
    id: UUID,
    item: ItemIdentifier,
    recursive: Bool,
    version: SocketItemVersion?,
    mega: any MegaProtocol
  ) async throws {
    defer {
      if deleting[item]?.id == id {
        deleting[item] = nil
      }
    }
    while let run = running[item] {
      _ = await run.task.value
    }
    let reader = ItemStoreReader(url: storeURL)
    // A finished upload no call claimed has no item row, but its node is the
    // user's last save. The delete waits for it above and trashes that node.
    if let marker = await uploads.unclaimedUpload(item) {
      guard let rubbish = try reader.rubbishHandle() else {
        throw UploadFailure.trashUnavailable
      }
      let moved: MegaNode
      do {
        moved = try await mega.move(marker.node.handle, to: rubbish)
      } catch MegaError.nodeNotFound {
        // The move reports the same error for a stale Rubbish Bin handle and
        // for a source MEGA no longer has. A stale bin keeps the marker; a
        // missing source must not leave its row behind, because the change
        // feed filtered that removal while the marker existed.
        let sourceExists: Bool
        do {
          _ = try await mega.node(marker.node.handle)
          sourceExists = true
        } catch MegaError.nodeNotFound {
          sourceExists = false
        }
        guard !sourceExists else { throw UploadFailure.trashUnavailable }
        try? ItemStoreWriter(url: storeURL).deleteItemRows(
          identifier: item, now: clock.now)
        try? ItemStoreWriter(url: storeURL).deleteUnclaimedUpload(identifier: item)
        await callbacks.storeDidChange()
        return
      }
      guard
        let stored = try ItemStoreWriter(url: storeURL).claimUnclaimedUpload(
          identifier: item, node: moved, inTrash: true, now: clock.now)
      else {
        throw UploadFailure.itemMissing
      }
      await callbacks.storeDidChange()
      await uploads.removeStaged(item)
      logger?.info(
        "app moved a finished upload to the Rubbish Bin",
        .identifier(item.hex),
        .identifier(stored.handle.hex)
      )
      return
    }
    guard let row = try reader.item(item) else {
      // The change feed already removed it, so the deletion holds.
      return
    }
    // A non-recursive delete of a folder with children is refused, outside the
    // Trash as well as inside it (`NSFileProviderReplicatedExtension.h:783-786`).
    if row.kind == .folder, !recursive,
      try !reader.page(parent: item, after: nil, limit: 1).items.isEmpty
    {
      throw UploadFailure.directoryNotEmpty
    }
    let inTrash = try Self.isInTrash(row, reader: reader)
    if inTrash, let version, !Self.matches(version, row: row) {
      switch Self.deleteIntent(version, row: row, reader: reader) {
      case .alreadyTrashed:
        // The earlier call moved the item here; a retry must not escalate.
        return
      case .rejected:
        throw UploadFailure.deletionRejected(row)
      case .delete:
        break
      }
    }
    if !inTrash {
      _ = try await change(
        item: item,
        name: row.name,
        destination: .trash,
        mega: mega,
        allowArmedEdit: false,
        awaitDelete: false
      )
      return
    }
    try await performDelete(item: item, row: row, mega: mega)
  }
}
// swiftlint:enable file_length
