import Foundation

/// A conflict inside a package copies the whole package (ADR-0005, CONF-9).
///
/// A package is the outermost ancestor folder whose extension conforms to
/// `com.apple.package`. Renaming or adding a file inside one breaks the
/// document, so the conflict resolves at the package: the Mac's package keeps
/// its identifiers and rows and takes the Conflicted-copy name, its tree is
/// rebuilt on MEGA from the Mac's files, and the cloud package comes back beside
/// it under the original name once the copy's rename reached the disk.
extension AccountUploads {
  /// One row of a package, and where it sits below the package's root.
  struct PackageEntry: Sendable {
    let row: StoredItem
    let path: [String]
    /// How far below the package the row sits, which is its path's length.
    var depth: Int { path.count }
  }

  /// The files whose staged save the copy takes instead of MEGA's content.
  struct EditedFiles: Sendable {
    var nodes: [ItemIdentifier: MegaNode] = [:]
    var claimed: [ItemIdentifier: StagedEdit] = [:]
  }

  /// The package a stored item lives in, or nil. The item itself is not part of
  /// its own package, and a nested package resolves at the outermost one.
  func packageAncestor(
    of item: ItemIdentifier,
    reader: ItemStoreReader
  ) throws -> StoredItem? {
    var found: StoredItem?
    var parent = try reader.item(item)?.parent
    while let identifier = parent {
      guard let row = try reader.item(identifier) else { break }
      if row.kind == .folder, MacPackage.isPackage(name: row.name) {
        found = row
      }
      parent = row.parent
    }
    return found
  }

  /// One folder whose children a walk still has to visit.
  private struct PackageWalk: Sendable {
    let folder: ItemIdentifier
    let path: [String]
  }

  /// The package's rows below it, with their relative paths, so the build can
  /// make the same shape and the rows can pair by path.
  func packageEntries(
    below package: StoredItem,
    reader: ItemStoreReader
  ) throws -> [PackageEntry] {
    var entries: [PackageEntry] = []
    var frontier = [PackageWalk(folder: package.identifier, path: [])]
    while let walk = frontier.popLast() {
      var token: ItemPageToken?
      repeat {
        let page = try reader.page(parent: walk.folder, after: token, limit: 200)
        for child in page.items {
          let childPath = walk.path + [child.name]
          entries.append(PackageEntry(row: child, path: childPath))
          if child.kind == .folder {
            frontier.append(PackageWalk(folder: child.identifier, path: childPath))
          }
        }
        token = page.next
      } while token != nil
    }
    return entries
  }

  /// Answers the sibling saves the copy took over, and deletes their staged
  /// nodes for good, as a committed edit's node is deleted (ADR-0012).
  private func finish(
    _ record: StagedEdit,
    committed: [ItemIdentifier: StoredItem],
    edited: EditedFiles,
    mega: any MegaProtocol
  ) async {
    for (identifier, edit) in edited.claimed {
      if let row = committed[identifier] {
        packageResolved[identifier] = row
        completed[identifier] = row
      }
      await discard(edit, mega: mega)
    }
    await discard(record, mega: mega)
  }

  /// Marks a staged edit committed and deletes its node for good. A node MEGA
  /// will not delete leaves its record for the cleanup.
  private func discard(_ edit: StagedEdit, mega: any MegaProtocol) async {
    try? ItemStoreWriter(url: storeURL).markStagedCommitted(name: edit.name)
    guard let handle = edit.stagedHandle else { return }
    do {
      try await mega.remove(handle)
      try? ItemStoreWriter(url: storeURL).deleteStagedEdit(name: edit.name)
    } catch {
      logger?.error("app could not delete the staged node", .error(error))
    }
  }

  /// Posts the conflict's notification for the package's copy.
  private func announce(_ name: String, package: StoredItem) {
    let account = accountEmail
    let date = clock.now
    let notifier = notifier
    Task {
      await notifier.notify(.conflictedCopy(account: account, name: name, date: date))
    }
    logger?.info(
      "app kept a Conflicted copy of a package",
      .identifier(package.identifier.hex),
      .name(name)
    )
  }

  // MARK: The resolution

  /// Resolves a conflict at the package that holds the item, or nil when a
  /// build another save started placed nothing for this save: the caller checks
  /// again with the rows that build wrote. The sibling saves inside the package
  /// wait for the build and answer the rows it writes, so no save commits into
  /// the tree the build is replacing (ADR-0005, ADR-0012).
  func packageConflict(
    _ call: Call,
    record: StagedEdit,
    package: ItemIdentifier,
    mega: any MegaProtocol
  ) async throws -> StoredItem? {
    // A build another save started owns every save it took over. A build that
    // failed leaves none, and this save checks again then.
    if let running = packageBuilds[package] {
      _ = try? await running.value
      return packageResolved.removeValue(forKey: call.item)
    }
    let task = Task { [weak self] () throws -> StoredItem in
      guard let self else { throw UploadFailure.superseded }
      return try await self.resolvePackageConflict(
        call, record: record, package: package, mega: mega)
    }
    packageBuilds[package] = task
    defer { packageBuilds[package] = nil }
    return try await task.value
  }

  /// Waits for the package build that holds the item, so a save stages into the
  /// tree the build writes instead of the one it replaces. The build's task
  /// resuming resumes it, and a build that never finishes waits as a copy that
  /// never finishes does. It takes nothing: a newer save must upload its own
  /// bytes over the row the build wrote.
  func waitForPackageBuild(containing item: ItemIdentifier) async {
    _ = await waitForPackageBuildIfAny(containing: item)
  }

  /// The same wait, and whether a build was running. A save whose check finished
  /// while one was running goes round its check again rather than copying into
  /// the tree that build replaces.
  func waitForPackageBuildIfAny(containing item: ItemIdentifier) async -> Bool {
    guard
      let package = try? packageAncestor(
        of: item, reader: ItemStoreReader(url: storeURL)),
      let running = packageBuilds[package.identifier]
    else { return false }
    _ = try? await running.value
    return true
  }

  /// The row a package build placed for the item, when the build took that
  /// save over. Its own commit answers it, once.
  func placedPackageRow(for item: ItemIdentifier) -> StoredItem? {
    packageResolved.removeValue(forKey: item)
  }

  private func resolvePackageConflict(
    _ call: Call,
    record: StagedEdit,
    package identifier: ItemIdentifier,
    mega: any MegaProtocol
  ) async throws -> StoredItem {
    let reader = ItemStoreReader(url: storeURL)
    // The row the caller saw may be older than a build that just ran, so the
    // build reads the package again before it decides anything (ADR-0005).
    guard let package = try reader.item(identifier) else {
      throw UploadFailure.noSuchItem
    }
    let entries = try packageEntries(below: package, reader: reader)
    try await removeRecordedCopy(package: package.identifier, mega: mega)
    let copyName = try await copyName(
      for: package, record: record, reader: reader, mega: mega)
    try? ItemStoreWriter(url: storeURL).setStagedCopy(
      name: record.name, copyName: copyName, conflicted: true,
      target: .parent(package.parent), cloudHandle: package.handle)
    let parentHandle = try Self.target(
      .parent(package.parent), reader: reader, storeURL: storeURL
    ).handle
    let edited = try await incorporatedEdits(
      entries: entries, current: record, mega: mega)
    defer {
      for identifier in edited.claimed.keys {
        endCommit(identifier)
      }
    }
    let root = try await mega.createFolder(named: copyName, in: parentHandle)
    try? ItemStoreWriter(url: storeURL).recordPackageCopy(
      identifier: package.identifier,
      node: PackageCopyNode(handle: root.handle, depth: 0))
    let built = try await buildCopy(
      entries: entries, package: package, root: root, edited: edited.nodes, mega: mega)
    let write = try await packageRows(
      entries: entries, package: package, root: root, mega: mega)
    let pending = PendingCloudVersion(
      identifier: package.identifier, cloudHandle: package.handle,
      cloudName: package.name, cloudParent: parentHandle, createdAt: clock.now)
    let committed = try ItemStoreWriter(url: storeURL).commitPackage(
      write.rows, dropped: write.dropped, pendingCloud: pending,
      package: package.identifier, now: clock.now)
    await finish(record, committed: committed, edited: edited, mega: mega)
    guard let result = committed[call.item] else { throw UploadFailure.itemMissing }
    announce(copyName, package: package)
    schedulePublication(item: package.identifier)
    await callbacks.storeDidChange()
    return result
  }

  /// Deletes the nodes an earlier attempt at this package recorded, deepest
  /// first, and nothing else. They are keyed by the package, so whichever file
  /// in it resolves next clears a failed attempt's tree before it builds; the
  /// cloud tree is never recorded, so it is never touched (ADR-0005).
  func removeRecordedCopy(package: ItemIdentifier, mega: any MegaProtocol) async throws {
    let reader = ItemStoreReader(url: storeURL)
    guard let recorded = try? reader.packageCopyNodes(identifier: package), !recorded.isEmpty
    else { return }
    for node in recorded {
      do {
        try await mega.remove(node.handle)
      } catch MegaError.nodeNotFound {
        continue
      } catch {
        // The record keeps what is left, so a retry finishes the cleanup rather
        // than building a second copy beside the stale one.
        logger?.error("app could not delete a partial package copy", .error(error))
        throw error
      }
    }
    try? ItemStoreWriter(url: storeURL).clearPackageCopy(identifier: package)
    logger?.info(
      "app deleted a partial package copy", .identifier(package.hex),
      .count(recorded.count))
  }

  /// The Conflicted copy's name: the one an earlier attempt recorded, or a free
  /// one beside the package.
  private func copyName(
    for package: StoredItem,
    record: StagedEdit,
    reader: ItemStoreReader,
    mega: any MegaProtocol
  ) async throws -> String {
    if record.conflicted, let recorded = record.copyName {
      return recorded
    }
    let parentHandle = try Self.target(
      .parent(package.parent), reader: reader, storeURL: storeURL
    ).handle
    let names = try await takenNames(
      folder: parentHandle, parent: package.parent, extra: [], mega: mega)
    return ConflictedCopyName.make(
      original: package.name, at: clock.now,
      isTaken: { candidate in names.contains { MacName.isSame($0, candidate) } })
  }

  /// The package's files with a staged save. Their staged nodes hold the Mac's
  /// bytes, so the copy takes those; a running transfer's node is awaited, and
  /// every sibling save is claimed so it cannot commit into the old tree.
  func incorporatedEdits(
    entries: [PackageEntry],
    current: StagedEdit,
    mega: any MegaProtocol
  ) async throws -> EditedFiles {
    let files = Set(entries.filter { $0.row.kind == .file }.map(\.row.identifier))
    var newest: [ItemIdentifier: StagedEdit] = [current.identifier: current]
    for edit in (try? ItemStoreReader(url: storeURL).stagedEdits()) ?? []
    where files.contains(edit.identifier) {
      if let seen = newest[edit.identifier], seen.createdAt >= edit.createdAt { continue }
      newest[edit.identifier] = edit
    }
    var edited = EditedFiles()
    for (identifier, edit) in newest where !edit.committed {
      let isCurrent = identifier == current.identifier
      // The save this resolution answers must keep its own bytes. A staged node
      // and clone that are both gone cannot be replaced with the cloud's
      // content: the resolution fails, and the system's retry sends the file
      // again. A sibling save that cannot be had keeps its content version in
      // the copy and uploads over it itself (ADR-0005).
      guard let node = await stagedNode(for: edit, mega: mega) else {
        if isCurrent { throw UploadFailure.itemMissing }
        continue
      }
      edited.nodes[identifier] = node
      if !isCurrent {
        beginCommit(identifier)
        edited.claimed[identifier] = edit
      }
    }
    return edited
  }

  /// The node holding the Mac's bytes for a staged save: the staged node, the
  /// one a running transfer is about to write, or a fresh upload of the clone.
  func stagedNode(for edit: StagedEdit, mega: any MegaProtocol) async -> MegaNode? {
    var node: MegaNode?
    if let handle = edit.stagedHandle {
      node = try? await mega.node(handle)
    } else {
      node = await waitForStagedNode(edit, mega: mega)
    }
    if node == nil {
      node = await uploadClone(for: edit, mega: mega)
    }
    return node
  }

  /// Waits for the staged node a running save's transfer writes. It ends four
  /// ways: the record names a node, the run ends without one, the deadline
  /// passes, or the task is cancelled. The save's own `finishStaged` writes the
  /// record, which is what the next poll sees.
  private func waitForStagedNode(
    _ edit: StagedEdit,
    mega: any MegaProtocol
  ) async -> MegaNode? {
    let deadline = clock.now.addingTimeInterval(Self.uploadIdleTimeout + 5)
    var idle = 0
    while clock.now < deadline {
      if Task.isCancelled { return nil }
      let record = try? ItemStoreReader(url: storeURL).stagedEdit(name: edit.name)
      if let handle = record?.stagedHandle {
        if let node = try? await mega.node(handle) { return node }
      } else if running[edit.identifier] == nil {
        idle += 1
        if idle >= 3 { return nil }
      } else {
        idle = 0
      }
      do {
        try await clock.sleep(for: 0.02)
      } catch {
        return nil
      }
    }
    return nil
  }

  /// Uploads the staged clone again when its node is gone: the Mac's bytes are
  /// still in the app's staging directory, so the copy can keep them.
  private func uploadClone(
    for edit: StagedEdit,
    mega: any MegaProtocol
  ) async -> MegaNode? {
    let clone = stagingURL.appendingPathComponent(edit.identifier.hex)
    guard FileManager.default.fileExists(atPath: clone.path) else { return nil }
    guard let folder = try? await staging.ensure(mega: mega) else { return nil }
    return try? await mega.uploadFile(
      at: clone, named: Self.stagedName(), in: folder, as: MegaUploadToken()
    ) { _ in
      // The copy needs the node, not its byte counts.
    }
  }

  /// Builds the Mac's copy on MEGA: folders are made, an edited file copies its
  /// staged node, and every other file copies the node its own row holds. Each
  /// node is recorded as MEGA answers, so a retry deletes exactly these.
}
