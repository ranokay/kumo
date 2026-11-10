// swiftlint:disable file_length
import Foundation

/// The upload staging folder's housekeeping and the checks a call makes before
/// it starts.
extension AccountUploads {
  /// Deletes clones a crash left behind. A clone for a pending creation stays,
  /// because the system's retry uploads it.
  func sweepStaleFiles() {
    let manager = FileManager.default
    try? manager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
    guard
      let files = try? manager.contentsOfDirectory(
        at: stagingURL, includingPropertiesForKeys: nil)
    else {
      return
    }
    let reader = ItemStoreReader(url: storeURL)
    for file in files {
      guard let item = ItemIdentifier(hex: file.lastPathComponent) else {
        try? manager.removeItem(at: file)
        continue
      }
      let pending = (try? reader.pendingUpload(identifier: item)) ?? nil
      let row = (try? reader.item(item)) ?? nil
      let unclaimed = (try? reader.unclaimedUpload(identifier: item)) ?? nil
      if pending == nil, row == nil, unclaimed == nil {
        try? manager.removeItem(at: file)
      }
    }
  }

  /// A finished upload whose call timed out or never came. `deleteItem` uses it
  /// so the Rubbish Bin holds the last save.
  func unclaimedUpload(_ item: ItemIdentifier) -> UnclaimedUpload? {
    try? ItemStoreReader(url: storeURL).unclaimedUpload(identifier: item)
  }

  func removeStaged(_ item: ItemIdentifier) {
    try? FileManager.default.removeItem(at: stagingURL.appendingPathComponent(item.hex))
  }

  func validateParent(_ parent: ItemIdentifier?, reader: ItemStoreReader) throws {
    guard let parent else { return }
    guard let row = try reader.item(parent) else { throw UploadFailure.itemMissing }
    guard row.kind == .folder else { throw UploadFailure.notAFolder }
  }

  /// A creation whose completion was lost is already committed. The retry gets
  /// its row and starts no second upload (ADR-0003).
  func committedCreation(
    item: ItemIdentifier,
    template: String?,
    stagedPath: URL?
  ) throws -> StoredItem? {
    guard let template,
      let committed = try ItemStoreReader(url: storeURL).item(item)
    else {
      return nil
    }
    if let stagedPath {
      try? FileManager.default.removeItem(at: stagedPath)
    }
    try? ItemStoreWriter(url: storeURL).discardPendingUpload(identifier: item)
    completed[item] = committed
    logger?.info(
      "app answered a replayed creation",
      .identifier(item.hex),
      .identifier(template)
    )
    return committed
  }

  // MEGA may already have the creation: a crash between its answer and the
  // commit leaves the pending row and a reconciled row. Re-key the row MEGA
  // made to the identifier `createItem` minted, without asking MEGA for a
  // second folder or file.
  // swiftlint:disable:next function_parameter_count
  func adoptCreationMEGAAlreadyHad(
    item: ItemIdentifier,
    template: String?,
    name: String,
    parent: ItemIdentifier?,
    kind: MegaNodeKind,
    stagedPath: URL?
  ) throws -> StoredItem? {
    let reader = ItemStoreReader(url: storeURL)
    guard template != nil,
      let pending = try reader.pendingUpload(identifier: item),
      let sameName = try reader.item(named: name, parent: parent),
      sameName.kind == kind,
      sameName.identifier != item,
      sameName.creationDate >= pending.createdAt,
      kind == .folder || fileMatches(sameName, stagedPath: stagedPath)
    else {
      return nil
    }
    let node = MegaNode(
      handle: sameName.handle,
      parent: nil,
      name: sameName.name,
      kind: sameName.kind,
      size: sameName.size,
      creationDate: sameName.creationDate,
      modificationDate: sameName.modificationDate,
      fingerprint: sameName.fingerprint
    )
    let row = try ItemStoreWriter(url: storeURL).commitUpload(
      identifier: item,
      templateIdentifier: template,
      node: node,
      parent: sameName.parent,
      now: clock.now
    )
    if let stagedPath {
      try? FileManager.default.removeItem(at: stagedPath)
    }
    completed[item] = row
    logger?.info(
      "app adopted a creation MEGA already had",
      .identifier(item.hex),
      .identifier(row.handle.hex)
    )
    return row
  }

  /// A file this creation could have made has the staged clone's size and
  /// modification time. A same-name file the user just met on MEGA does not
  /// pass, so its bytes are uploaded instead of silently adopted (ADR-0005).
  func fileMatches(_ row: StoredItem, stagedPath: URL?) -> Bool {
    Self.fileMatches(size: row.size, date: row.modificationDate, stagedPath: stagedPath)
  }

  /// The same test against a node read from MEGA, for a creation whose store
  /// row the change feed has not written yet.
  static func fileMatches(size: Int64?, date: Date?, stagedPath: URL?) -> Bool {
    guard let stagedPath,
      let attributes = try? FileManager.default.attributesOfItem(atPath: stagedPath.path),
      let stagedSize = (attributes[.size] as? NSNumber)?.int64Value,
      let stagedDate = attributes[.modificationDate] as? Date,
      let date
    else {
      return false
    }
    return stagedSize == size && abs(stagedDate.timeIntervalSince(date)) <= 2
  }

  /// The item MEGA already has under a name the Mac treats as `name` in one
  /// folder. It reads MEGA's children rather than the store, so a node the
  /// change feed has not delivered still counts (CONF-10). It never reports the
  /// caller's own node, a running upload's node, or a finished upload no call
  /// has claimed (UPLOAD-15), so a caller can adopt or refuse safely.
  func clashingItem(
    named name: String,
    in folder: MegaHandle,
    parent: ItemIdentifier?,
    excluding item: ItemIdentifier?,
    isOwn: @Sendable (MegaNode) -> Bool = { _ in false },
    mega: any MegaProtocol
  ) async throws -> NameClashLookup {
    let reader = ItemStoreReader(url: storeURL)
    let own = ownHandles(of: item, reader: reader)
    let children = try await mega.children(of: folder)
    guard
      let node = children.first(where: {
        !own.contains($0.handle)
          && !isOwnClaim($0, item: item)
          && MacName.isSame($0.name, name)
      })
    else {
      return .none
    }
    if isOwn(node) {
      return .own(node)
    }
    if claims.matches(node: node) {
      return .settling
    }
    let unclaimed =
      (try? reader.unclaimedUploadHandles())
      ?? UnclaimedUploadHandles(finished: [], old: [])
    if unclaimed.finished.contains(node.handle) || unclaimed.old.contains(node.handle) {
      return .settling
    }
    if let row = try reader.item(handle: node.handle) {
      return .taken(NameClashMatch(item: row, node: node, adopted: false))
    }
    let row = try ItemStoreWriter(url: storeURL).adoptNode(node, parent: parent)
    return .taken(NameClashMatch(item: row, node: node, adopted: true))
  }

  /// The file a save of `row` would replace under the SDK's lookup, when another
  /// file in the folder holds the name's NFC form byte for byte (CONF-15). Folders
  /// are skipped, as `childnodebyname(parent, name, true)` skips them. nil when
  /// the lookup can only find the row's own node.
  func exposedTwin(
    of row: StoredItem,
    parent: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> MegaNode? {
    // The item's own nodes (its row, its finished Version and the replaced handle)
    // and a running upload's node are never another file, as in `clashingItem`.
    let reader = ItemStoreReader(url: storeURL)
    let own = ownHandles(of: row.identifier, reader: reader)
    let children = try await mega.children(of: parent)
    return children.first { child in
      child.kind == .file && !own.contains(child.handle)
        && !isOwnClaim(child, item: row.identifier)
        && MegaNameLookup.hits(child.name, for: row.name)
    }
  }

  /// A name for a save that renames its file away from a twin the SDK's lookup
  /// would hit. It is in NFC, the form the lookup sends, so the renamed file is
  /// the one a later lookup for it finds. It is free by the Mac's rule and by the
  /// lookup in the folder. Numbered as Finder bounces a name.
  func freeEditName(
    for name: String,
    parent: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> String {
    let children = try await mega.children(of: parent)
    var index = 2
    while true {
      let candidate = MegaNameLookup.query(Self.numbered(name, index))
      let taken = children.contains { child in
        MacName.isSame(child.name, candidate)
          || MegaNameLookup.hits(child.name, for: candidate)
      }
      if !taken {
        return candidate
      }
      index += 1
    }
  }

  /// CONF-15. A save whose name the SDK's lookup would hit on
  /// another file in its folder renames its own file on MEGA to a free name first.
  /// The upload then goes under that name, so the lookup can only find the file
  /// itself. Returns the renamed row, or nil when nothing is exposed. A creation
  /// and a call without content are never exposed.
  func renameExposedSave(  // swiftlint:disable:this function_parameter_count
    item: ItemIdentifier,
    template: String?,
    kind: MegaNodeKind,
    stagedPath: URL?,
    mega: any MegaProtocol,
    edits: AccountEdits
  ) async throws -> StoredItem? {
    guard template == nil, kind == .file, stagedPath != nil else { return nil }
    let reader = ItemStoreReader(url: storeURL)
    guard let row = try reader.item(item) else { return nil }
    let destination = AccountEdits.currentDestination(row)
    let target = try Self.target(destination, reader: reader, storeURL: storeURL)
    guard
      try await exposedTwin(of: row, parent: target.handle, mega: mega) != nil
    else {
      return nil
    }
    let free = try await freeEditName(for: row.name, parent: target.handle, mega: mega)
    return try await edits.change(item: item, name: free, destination: destination, mega: mega)
  }

  /// The handles the item being written already owns: its row's current handle,
  /// and a finished upload's node and replaced handle when one waits.
  private func ownHandles(
    of item: ItemIdentifier?,
    reader: ItemStoreReader
  ) -> Set<MegaHandle> {
    guard let item else { return [] }
    var handles: Set<MegaHandle> = []
    if let row = try? reader.item(item) {
      handles.insert(row.handle)
    }
    if let marker = (try? reader.unclaimedUpload(identifier: item)) ?? nil {
      handles.insert(marker.node.handle)
      if let old = marker.oldHandle {
        handles.insert(old)
      }
    }
    return handles
  }

  /// Whether the node is the running upload this item owns. A newer save that
  /// supersedes its own older run must not treat that run's node as a clash.
  private func isOwnClaim(_ node: MegaNode, item: ItemIdentifier?) -> Bool {
    guard let item else { return false }
    return claims.matches(node: node, item: item)
  }

  /// A creation whose name MEGA already has: a folder meeting a folder merges
  /// under the existing folder's identifier (`NSFileProviderReplicatedExtension.h:442-444`),
  /// and every other meeting is a collision. nil means nothing clashed.
  func resolveCreationClash(  // swiftlint:disable:this function_body_length
    plan: Call,
    request: UploadRequest,
    marker: UnclaimedUpload?,
    mega: any MegaProtocol
  ) async throws -> UploadOutcome? {
    guard marker == nil, request.template != nil else { return nil }
    let reader = ItemStoreReader(url: storeURL)
    guard try reader.item(request.item) == nil else { return nil }
    let pending = try reader.pendingUpload(identifier: request.item)
    let lookup = try await clashingItem(
      named: plan.targetName,
      in: plan.parentHandle,
      parent: plan.targetDestination.parentIdentifier,
      excluding: request.item,
      isOwn: { node in
        Self.isOwnCreation(
          node, request: request, pending: pending, stagedPath: request.stagedPath)
      },
      mega: mega
    )
    switch lookup {
    case .none:
      return nil
    case .settling:
      throw UploadFailure.busy
    case .own(let node):
      let row = try ItemStoreWriter(url: storeURL).commitUpload(
        identifier: request.item,
        templateIdentifier: request.template,
        node: node,
        parent: plan.targetDestination.parentIdentifier,
        now: clock.now
      )
      completed[request.item] = row
      logger?.info(
        "app adopted a creation MEGA already had",
        .identifier(request.item.hex),
        .identifier(row.handle.hex)
      )
      return UploadOutcome(
        row: row, baseName: request.name, baseDestination: request.targetDestination)
    case .taken(let match):
      if match.adopted {
        await callbacks.storeDidChange()
      }
      guard request.kind == .folder, match.item.kind == .folder else {
        try ItemStoreWriter(url: storeURL).markPendingCollision(identifier: request.item)
        throw UploadFailure.collision(match.item)
      }
      let writer = try ItemStoreWriter(url: storeURL)
      try writer.discardPendingUpload(identifier: request.item)
      let merged = try writer.commitUpload(
        identifier: match.item.identifier,
        templateIdentifier: request.template,
        node: match.node,
        parent: match.item.parent,
        inTrash: match.item.inTrash,
        now: clock.now
      )
      logger?.info(
        "app merged a folder MEGA already had",
        .identifier(request.item.hex),
        .identifier(merged.identifier.hex)
      )
      return UploadOutcome(
        row: merged, baseName: request.name, baseDestination: request.targetDestination)
    }
  }

  /// A creation retry after the system bounced the Mac's file: the free name the
  /// system chose, `name 2.ext`, `name 3.ext`, and so on. The first create still
  /// answers the collision error, which is what makes the system bounce it; this
  /// one uploads under the bounced name so the Mac's file stays there and MEGA's
  /// item keeps its name and handle.
  func freeCreationPlan(
    _ plan: Call,
    request: UploadRequest,
    pending: PendingUpload,
    mega: any MegaProtocol
  ) async throws -> Call {
    var index = 1
    while true {
      let candidate = index == 1 ? plan.targetName : Self.numbered(plan.targetName, index)
      let lookup = try await clashingItem(
        named: candidate,
        in: plan.parentHandle,
        parent: plan.targetDestination.parentIdentifier,
        excluding: request.item,
        isOwn: { node in
          Self.isOwnCreation(
            node, request: request, pending: pending, stagedPath: request.stagedPath)
        },
        mega: mega
      )
      switch lookup {
      case .none, .own:
        return plan.withTargetName(candidate)
      case .settling:
        throw UploadFailure.busy
      case .taken(let match):
        // An adopted node is a row the store did not hold until now, so the
        // working set must learn of it like the other two callers do.
        if match.adopted {
          await callbacks.storeDidChange()
        }
        index += 1
      }
    }
  }

  /// The free name fileproviderd bounces a collided file to: `Budget.xlsx`
  /// becomes `Budget 2.xlsx`, then `Budget 3.xlsx`. The `bounce-item` lines in
  /// docs/testing.md (CONF-10) show the numbering this follows.
  static func numbered(_ name: String, _ index: Int) -> String {
    let url = URL(fileURLWithPath: name)
    let suffix = url.pathExtension
    guard !suffix.isEmpty else { return "\(name) \(index)" }
    let base = url.deletingPathExtension().lastPathComponent
    return "\(base) \(index).\(suffix)"
  }

  /// The node a crashed creation of this pending row made, read from MEGA
  /// instead of the store. It is the creation's own node, not a clash.
  static func isOwnCreation(
    _ node: MegaNode,
    request: UploadRequest,
    pending: PendingUpload?,
    stagedPath: URL?
  ) -> Bool {
    guard let pending, node.kind == request.kind, node.creationDate >= pending.createdAt
    else {
      return false
    }
    if request.kind == .folder { return true }
    return fileMatches(size: node.size, date: node.modificationDate, stagedPath: stagedPath)
  }

  /// Refuses a save that renames or moves the item onto a name the Mac treats as
  /// taken, before an exposed save renames MEGA's file (CONF-15). A refused save
  /// then changes nothing on MEGA. `upload` checks the same request again.
  func refuseClashBeforeExposureRename(
    item: ItemIdentifier,
    name: String,
    destination: ItemDestination,
    moves: Bool,
    mega: any MegaProtocol
  ) async throws {
    guard let row = try ItemStoreReader(url: storeURL).item(item) else { return }
    let request = UploadRequest(
      item: item,
      template: nil,
      parent: row.parent,
      name: name,
      destination: destination,
      renames: true,
      moves: moves,
      kind: .file,
      stagedPath: nil,
      call: UUID()
    )
    try await validateChangeClash(request: request, row: row, mega: mega)
  }

  /// Refuses a saved edit that also renames or moves onto a name the Mac treats
  /// as taken. A plain save of the item's own file is a Version, not a
  /// creation, and is never checked (UPLOAD-11). The Trash is not a folder, so
  /// a move to the Rubbish Bin is never refused (MOVE-2, MOVE-3).
  func validateChangeClash(
    request: UploadRequest,
    row: StoredItem,
    mega: any MegaProtocol
  ) async throws {
    guard case .parent = request.destination else { return }
    let wantsRename = request.renames && !MacName.bytesEqual(request.name, row.name)
    let wantsMove = request.moves && request.destination != AccountEdits.currentDestination(row)
    guard wantsRename || wantsMove else { return }
    let reader = ItemStoreReader(url: storeURL)
    let target = try Self.target(
      request.destination, reader: reader, storeURL: storeURL)
    let lookup = try await clashingItem(
      named: request.name,
      in: target.handle,
      parent: target.parent,
      excluding: request.item,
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
}
