import Foundation

/// The second conflict check and the copy that commits a staged edit. The
/// copy resolves the file it replaces by name when it commits (ADR-0005,
/// ADR-0012).
extension AccountUploads {
  /// The second check and the copy, for a staged node a call claimed. A save
  /// that waited on a package build goes round again with fresh rows, so it
  /// never resolves from a package row the build has since replaced.
  func commitStaged(
    _ call: Call,
    record: StagedEdit,
    mega: any MegaProtocol
  ) async throws -> StoredItem {
    #if KUMO_DEBUG
      await stopPoints?.reach(DebugStopPoints.uploadCommit)
    #endif
    while true {
      // A package resolution writes the row of every save it took over; its own
      // commit answers that row.
      await waitForPackageBuild(containing: call.item)
      if let placed = placedPackageRow(for: call.item) {
        return placed
      }
      guard let stagedHandle = record.stagedHandle else { throw UploadFailure.itemMissing }
      let reader = ItemStoreReader(url: storeURL)
      guard let row = try reader.item(call.item) else {
        // MEGA deleted the file while the transfer ran: the staged node goes and
        // the system re-creates the local edit (ADR-0005, CONF-7).
        try await dropStaged(record, mega: mega)
        throw UploadFailure.noSuchItem
      }
      let check = try await checkConflict(
        item: call.item,
        base: call.reimport ? nil : (call.baseHandle ?? row.handle),
        stagedPath: call.stagedPath
          ?? stagingURL.appendingPathComponent(call.item.hex),
        mega: mega
      )
      switch check {
      case .missing:
        try await dropStaged(record, mega: mega)
        throw UploadFailure.noSuchItem
      case .sameContent(let cloud):
        try await dropStaged(record, mega: mega)
        return try await completeSameContent(
          item: call.item, cloud: cloud, stagedPath: call.stagedPath, mega: mega)
      case .none:
        // A package build may have placed this row while the check ran, or
        // started and be about to replace the tree this save would copy into.
        if let placed = packageResolved.removeValue(forKey: call.item) {
          return placed
        }
        if await waitForPackageBuildIfAny(containing: call.item) {
          continue
        }
        guard
          let cloud = try await currentCloudNode(
            for: row, folder: try currentFolder(for: row, reader: reader), mega: mega)
        else {
          throw UploadFailure.itemMissing
        }
        let target = try destination(of: cloud, reader: reader)
        let folder = try Self.target(target, reader: reader, storeURL: storeURL).handle
        try ItemStoreWriter(url: storeURL).setStagedCopy(
          name: record.name, copyName: cloud.name, conflicted: false,
          target: target, cloudHandle: nil)
        let copied = try await copyAndCommit(
          CopyPlan(
            record: record, stagedHandle: stagedHandle, cloud: cloud, folder: folder,
            target: target, name: cloud.name, conflicted: false, row: row,
            pendingCloud: nil, adopted: nil),
          mega: mega)
        // A build that started while the copy ran owns this row: answer the one
        // it wrote. Past this point the ADR-0005 gap applies: a copy already
        // sent when the build starts lands in the tree it replaces.
        return packageResolved.removeValue(forKey: call.item) ?? copied
      case .conflict(let cloud):
        // A conflict inside a package resolves at the package (ADR-0005, CONF-9).
        guard let package = try packageAncestor(of: call.item, reader: reader) else {
          return try await commitConflict(
            call, record: record, stagedHandle: stagedHandle, row: row, cloud: cloud,
            mega: mega)
        }
        if let resolved = try await packageConflict(
          call, record: record, package: package.identifier, mega: mega)
        {
          return resolved
        }
      // The build that ran placed nothing for this save: check again with the
      // rows it wrote.
      }
    }
  }

  /// The copy that keeps the Mac's edit: the cloud version stays under its own
  /// name, and the copy takes a free Conflicted-copy name (ADR-0005).
  private func commitConflict(
    _ call: Call,
    record: StagedEdit,
    stagedHandle: MegaHandle,
    row: StoredItem,
    cloud: MegaNode,
    mega: any MegaProtocol
  ) async throws -> StoredItem {
    let reader = ItemStoreReader(url: storeURL)
    let target = try destination(of: cloud, reader: reader)
    let folder = try Self.target(target, reader: reader, storeURL: storeURL).handle
    // A retry keeps the name and target its earlier attempt recorded, so a
    // copy MEGA accepted before a crash is found instead of made twice.
    let copyName: String
    if record.conflicted, let recorded = record.copyName {
      copyName = recorded
    } else {
      let names = try await takenNames(
        folder: folder, parent: target.parentIdentifier,
        extra: [row.name, call.requestName], mega: mega)
      copyName = ConflictedCopyName.make(
        original: call.requestName, at: clock.now,
        isTaken: { candidate in names.contains { MacName.isSame($0, candidate) } })
    }
    try ItemStoreWriter(url: storeURL).setStagedCopy(
      name: record.name, copyName: copyName, conflicted: true,
      target: target, cloudHandle: cloud.handle)
    let adopted = try await adoptedCopy(
      named: copyName, stagedHandle: stagedHandle, folder: folder, mega: mega)
    // A hold a failed earlier attempt left cannot outlive its copy: release
    // what it kept before this attempt starts its own.
    if let old = cloudHolds.removeValue(forKey: call.item) {
      let held = claims.endHold(old)
      callbacks.releaseHeld(held)
    }
    let hold = claims.beginHold(
      item: call.item, oldHandle: cloud.handle, parent: folder,
      name: cloud.name, kind: .file)
    cloudHolds[call.item] = hold
    let pending = PendingCloudVersion(
      identifier: call.item, cloudHandle: cloud.handle,
      cloudName: cloud.name, cloudParent: folder, createdAt: clock.now)
    let committed: StoredItem
    do {
      committed = try await copyAndCommit(
        CopyPlan(
          record: record, stagedHandle: stagedHandle, cloud: cloud, folder: folder,
          target: target, name: copyName, conflicted: true, row: row,
          pendingCloud: pending, adopted: adopted),
        mega: mega)
    } catch {
      let held = claims.endHold(hold)
      if cloudHolds[call.item] == hold {
        cloudHolds.removeValue(forKey: call.item)
      }
      callbacks.releaseHeld(held)
      throw error
    }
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
      let copy: MegaNode
      if let adopted = plan.adopted {
        copy = adopted
      } else {
        copy = try await mega.copy(stagedHandle, to: folder, as: name)
      }
      let committed = try ItemStoreWriter(url: storeURL).commitUpload(
        identifier: record.identifier,
        node: copy,
        parent: target.parentIdentifier,
        commit: .init(
          inTrash: target == .trash, conflictedCopy: conflicted,
          pendingCloud: plan.pendingCloud),
        now: clock.now
      )
      let held = claims.end(record.identifier, generation: claim)
      let owned = Set([copy.handle, row.handle, cloud?.handle].compactMap { $0 })
      callbacks.releaseHeld(held.filter { !owned.contains($0.node.handle) })
      completed[record.identifier] = committed
      if conflicted {
        committedConflict.insert(record.identifier)
      }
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

  /// A copy an earlier attempt made and MEGA accepted before the process died:
  /// same name, same folder, and the staged content's fingerprint.
  private func adoptedCopy(
    named name: String,
    stagedHandle: MegaHandle,
    folder: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> MegaNode? {
    guard let staged = try? await mega.node(stagedHandle),
      let fingerprint = staged.fingerprint
    else {
      return nil
    }
    let children = try await mega.children(of: folder)
    return children.first {
      $0.kind == .file && MacName.isSame($0.name, name) && $0.fingerprint == fingerprint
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
  func supersede(_ record: StagedEdit, mega: any MegaProtocol) async {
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

  /// Drops the staged edit the store still holds for the item, deleting its
  /// node for good, and the nodes a package resolution recorded for the package
  /// it was resolving. A save whose item MEGA deleted leaves no copy on MEGA
  /// (ADR-0005, CONF-7), and a partial package copy behind it does not survive
  /// either. The staged record's cloud handle names the package that attempt
  /// was for, which is how the records are found once the item's row has gone.
  func discardStagedEdit(item: ItemIdentifier, mega: any MegaProtocol) async {
    let reader = ItemStoreReader(url: storeURL)
    guard let record = try? reader.stagedEdit(identifier: item) else { return }
    await supersede(record, mega: mega)
    guard let cloud = record.cloudHandle, let package = try? reader.item(handle: cloud),
      package.kind == .folder
    else { return }
    try? await removeRecordedCopy(package: package.identifier, mega: mega)
  }

  func stagedCall(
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
      reimport: request.reimport,
      requestName: request.name,
      requestDestination: request.destination,
      renames: request.renames,
      moves: request.moves
    )
  }

  /// The plan's base, so the engine applies the Mac's rename or move on top of
  /// the copy (UPLOAD-1, MOVE-1) and never renames the copy this upload made.
  /// A later save of that copy is an ordinary save: the row's lifetime flag
  /// says nothing about this call.
  func outcome(for call: Call, row: StoredItem) -> UploadOutcome {
    let madeCopy = committedConflict.remove(call.item) != nil
    if madeCopy {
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

}
