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
    allowArmedEdit: Bool = true
  ) async throws -> StoredItem {
    await uploads.awaitRunning(item)
    let reader = ItemStoreReader(url: storeURL)
    guard let row = try reader.item(item) else { throw UploadFailure.itemMissing }
    var name = name
    var destination = destination
    #if KUMO_DEBUG
      if allowArmedEdit, let armed = takeArmed(item) {
        if let armedName = armed.name, !armedName.isEmpty {
          name = armedName
        }
        if let parent = armed.parent {
          destination = .parent(parent)
        }
      }
    #endif
    if running[item] == nil, row.name == name, destination == Self.currentDestination(row) {
      return row
    }
    // One ten-second limit covers the whole change: any older change for the
    // item it must queue behind, and its own MEGA request. The work itself
    // carries on when the call fails (ADR-0012).
    let task = Task { [weak self] in
      guard let self else { throw UploadFailure.superseded }
      return try await self.serializedChange(
        item: item, name: name, destination: destination, mega: mega)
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

  private func wait(for run: Run) async throws -> StoredItem {
    do {
      try await CompletionRace.wait(
        timeout: AccountUploads.contentlessTimeout,
        clock: clock
      ) {
        _ = try Self.stored(from: await run.task.value)
      }
    } catch CompletionRace.Failure.timedOut {
      logger?.warning("app edit call timed out")
      throw UploadFailure.serverUnreachable
    }
    return try Self.stored(from: await run.task.value)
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
          throw UploadFailure.itemMissing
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
        throw UploadFailure.itemMissing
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
    let target = try Self.target(
      call.destination, reader: reader, rootHandle: rootHandle, rubbishHandle: rubbishHandle)
    var node: MegaNode?
    if call.name != call.row.name {
      node = try await call.mega.rename(call.row.handle, to: call.name)
    }
    let currentParent = try Self.currentParentHandle(
      call.row, reader: reader, rootHandle: rootHandle, rubbishHandle: rubbishHandle)
    if target.handle != currentParent {
      node = try await call.mega.move(call.row.handle, to: target.handle)
    }
    return (node, target)
  }

  private func finish(_ id: UUID, call: Call) {
    if running[call.item]?.id == id {
      running[call.item] = nil
    }
  }

  private func startDelete(
    item: ItemIdentifier,
    row: StoredItem,
    mega: any MegaProtocol
  ) -> Task<Void, any Error> {
    Task { [weak self] in
      guard let self else { throw UploadFailure.superseded }
      await self.pending.begin()
      do {
        try await mega.remove(row.handle)
        _ = try ItemStoreWriter(url: self.storeURL).deleteItemRows(
          identifier: item, now: self.clock.now)
        await self.callbacks.storeDidChange()
        await self.pending.end()
        self.logger?.info("app deleted an item for good", .identifier(item.hex))
      } catch {
        await self.pending.end()
        self.logger?.error("app delete failed", .identifier(item.hex), .error(error))
        throw error
      }
    }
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
    destination: ItemDestination,
    mega: any MegaProtocol
  ) async throws -> StoredItem {
    while true {
      if let run = running[item] {
        if run.name == name, run.destination == destination {
          return try await Self.stored(from: await run.task.value)
        }
        _ = await run.task.value
        continue
      }
      let reader = ItemStoreReader(url: storeURL)
      guard let current = try reader.item(item) else {
        throw UploadFailure.itemMissing
      }
      if current.name == name, destination == Self.currentDestination(current) {
        return current
      }
      let run = start(
        item: item, row: current, name: name, destination: destination, mega: mega)
      running[item] = run
      return try await Self.stored(from: await run.task.value)
    }
  }

  /// Deletes the item. One outside the Rubbish Bin moves there and comes back
  /// through the working set as a Trash item; one already in the bin is
  /// deleted for good (ADR-0005). The ten-second limit covers any older change
  /// for the item it queues behind and the delete itself (ADR-0012).
  func delete(
    item: ItemIdentifier,
    recursive: Bool,
    mega: any MegaProtocol
  ) async throws {
    await uploads.awaitRunning(item)
    let task = Task { [weak self] in
      guard let self else { throw UploadFailure.superseded }
      try await self.serializedDelete(item: item, recursive: recursive, mega: mega)
    }
    do {
      try await CompletionRace.wait(
        timeout: AccountUploads.contentlessTimeout,
        clock: clock
      ) {
        try await task.value
      }
    } catch CompletionRace.Failure.timedOut {
      logger?.warning("app delete call timed out", .identifier(item.hex))
      throw UploadFailure.serverUnreachable
    }
    try await task.value
  }

  /// Deletes the item once no change for it is in flight, and re-reads
  /// `running[item]` after each wait so the two never overlap.
  private func serializedDelete(
    item: ItemIdentifier,
    recursive: Bool,
    mega: any MegaProtocol
  ) async throws {
    while let run = running[item] {
      _ = await run.task.value
    }
    let reader = ItemStoreReader(url: storeURL)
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
    guard try Self.isInTrash(row, reader: reader) else {
      _ = try await change(
        item: item,
        name: row.name,
        destination: .trash,
        mega: mega,
        allowArmedEdit: false
      )
      return
    }
    try await startDelete(item: item, row: row, mega: mega).value
  }
}
