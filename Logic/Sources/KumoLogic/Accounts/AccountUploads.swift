import Foundation

// The upload run, waiter and unclaimed-claim rules stay together so their
// ordering is visible in one place.
// swiftlint:disable file_length

/// A change made on the Mac failed before MEGA took it (ADR-0012). The pending
/// row and the staged clone stay, so the system's retry can finish the work.
public enum UploadFailure: Error, Equatable, CustomStringConvertible {
  /// MEGA did not answer a content-less change within its 10 seconds, an
  /// upload made no progress for 30 seconds, or the app could not be reached.
  case serverUnreachable
  case notSignedIn
  /// The item or its parent is not in the store, or the staged clone is gone.
  case itemMissing
  case notAFolder
  case invalidStagingPath
  /// A newer save replaced the staged clone while this run was uploading.
  case superseded
  /// The store has no Rubbish Bin yet, so a move to the Trash cannot name one.
  case trashUnavailable
  /// A folder with children was deleted without the system's recursive option.
  case directoryNotEmpty
  /// The name is taken by an item MEGA already has (ADR-0005, CONF-10).
  case collision(StoredItem)
  /// Another change owns the item the name lookup found: a running upload's
  /// claim or a finished upload no call has claimed. The system retries later
  /// (UPLOAD-15).
  case busy
  /// The item is gone, so the rename, move or save has nothing to apply. The
  /// system answers a save with a `createItem` for the local edit (ADR-0005).
  case noSuchItem
  /// The Mac deleted an item the provider has a newer Version of. The row is
  /// the item's latest state, which the system needs to put it back on disk
  /// (`NSFileProviderError.h:51-54`, ADR-0005, CONF-7).
  case deletionRejected(StoredItem)
  /// The user cancelled this item's upload. The call and its retries fail with
  /// this until the file changes, the Drive is retried or the item is deleted
  /// (ADR-0013).
  case cancelledByUser

  public var description: String {
    switch self {
    case .serverUnreachable: return "MEGA did not answer the change"
    case .notSignedIn: return "the Account is not signed in"
    case .itemMissing: return "the item is not in the store"
    case .notAFolder: return "the parent is not a folder"
    case .invalidStagingPath: return "the staged file is not this item's clone"
    case .superseded: return "a newer save replaced this upload"
    case .trashUnavailable: return "the Rubbish Bin is not in the store yet"
    case .directoryNotEmpty: return "the folder still holds items"
    case .collision(let item): return "the name is taken by \(item.name)"
    case .busy: return "another change to MEGA is still settling"
    case .noSuchItem: return "the item is not on MEGA any more"
    case .deletionRejected: return "MEGA has a newer Version of the item"
    case .cancelledByUser: return "Upload cancelled"
    }
  }
}

/// What the debug socket reports about one upload, for UPLOAD-18's byte
/// evidence and UPLOAD-4's progress.
public struct UploadState: Sendable, Equatable {
  public let item: String
  public let name: String
  public let transferred: Int64
  public let total: Int64
  public let resumedFrom: Int64?
  public let running: Bool

  public init(
    item: String,
    name: String,
    transferred: Int64,
    total: Int64,
    resumedFrom: Int64?,
    running: Bool
  ) {
    self.item = item
    self.name = name
    self.transferred = transferred
    self.total = total
    self.resumedFrom = resumedFrom
    self.running = running
  }
}

/// Runs one Account's uploads and keeps no queue: a call starts its upload when
/// it arrives, and the Drive's upload slots set how many run at once (ADR-0012,
/// ADR-0013).
///
/// A run may have no call waiting: a 30-second stall fails the call, and the
/// SDK carries on. A run that finishes then writes an unclaimed marker rather
/// than an item, so Finder sees neither the new file nor its new content
/// version until a later call picks the marker up. The SDK's own resumed uploads
/// register here as runs too, so a retry, a newer save and `deleteItem` all see
/// them.
actor AccountUploads {  // swiftlint:disable:this type_body_length
  /// Everything one run needs. It also carries the MEGA client, so a run never
  /// reads an engine field after its caller returns.
  struct Call: Sendable {
    let item: ItemIdentifier
    let template: String?
    /// The folder the content uploads into, and the name it uploads under.
    let targetDestination: ItemDestination
    let parentHandle: MegaHandle
    let targetName: String
    /// Where this upload started from, so a call that asks for no change keeps
    /// a newer state MEGA already holds.
    let baseName: String
    let baseDestination: ItemDestination
    let kind: MegaNodeKind
    let stagedPath: URL?
    let stamp: UploadStamp
    /// The node MEGA holds for the item when this upload replaces it. A stale
    /// marker's node, when one waits, is what the new Version removes.
    let oldHandle: MegaHandle?
    /// The handle the item's row holds, unchanged across unclaimed Versions.
    /// A marker must keep this one hidden through every later finish, or a
    /// reload would remove the row its user is still editing.
    let rowHandle: MegaHandle?
    let mega: any MegaProtocol
    /// The staged record of a content edit. Set only when this run uploads the
    /// clone to the staging folder; the copy commit and the row follow it.
    let stagedEdit: StagedEdit?
    /// The conflict base Finder reported, for the second check.
    let baseHandle: MegaHandle?
    /// True for the edit a re-import found on disk, which has no base version
    /// (ADR-0005, CONF-12).
    let reimport: Bool
    /// The name and folder the Mac asked the item to have after the save.
    let requestName: String
    let requestDestination: ItemDestination
    let renames: Bool
    let moves: Bool

    /// The same plan under another name, for a creation retry that picks the
    /// free name the system bounced the Mac's file to.
    func withTargetName(_ name: String) -> Call {
      Call(
        item: item,
        template: template,
        targetDestination: targetDestination,
        parentHandle: parentHandle,
        targetName: name,
        baseName: baseName,
        baseDestination: baseDestination,
        kind: kind,
        stagedPath: stagedPath,
        stamp: stamp,
        oldHandle: oldHandle,
        rowHandle: rowHandle,
        mega: mega,
        stagedEdit: stagedEdit,
        baseHandle: baseHandle,
        reimport: reimport,
        requestName: requestName,
        requestDestination: requestDestination,
        renames: renames,
        moves: moves
      )
    }
  }

  struct UploadRequest: Sendable {
    let item: ItemIdentifier
    let template: String?
    /// What the call asks the item to be after the upload.
    let destination: ItemDestination
    let name: String
    /// True only when the call itself asked for the name or the parent to
    /// change. A retry that carries the row's values asks for neither.
    let renames: Bool
    let moves: Bool
    /// Where the content goes. A saved edit uploads over the row's own name and
    /// parent, so a rename never becomes a new file.
    let targetDestination: ItemDestination
    let targetName: String
    let kind: MegaNodeKind
    let stagedPath: URL?
    /// Finder's content version for a save, which the conflict checks compare
    /// against MEGA's current one.
    let baseHandle: MegaHandle?
    /// True for the edit a re-import found on disk. It has no base version, so
    /// the Mac's bytes are its own Version and the upload becomes a Conflicted
    /// copy through the ordinary save path (ADR-0005, CONF-12).
    let reimport: Bool
    let call: UUID

    init(  // NOSONAR: the request's fields travel together.
      item: ItemIdentifier,
      template: String?,
      parent: ItemIdentifier?,
      name: String,
      destination: ItemDestination? = nil,
      renames: Bool = true,
      moves: Bool = true,
      targetParent: ItemIdentifier? = nil,
      targetDestination: ItemDestination? = nil,
      targetName: String? = nil,
      kind: MegaNodeKind,
      stagedPath: URL?,
      baseHandle: MegaHandle? = nil,
      reimport: Bool = false,
      call: UUID
    ) {
      self.item = item
      self.template = template
      self.destination = destination ?? .parent(parent)
      self.name = name
      self.renames = renames
      self.moves = moves
      self.targetDestination = targetDestination ?? .parent(targetParent ?? parent)
      self.targetName = targetName ?? name
      self.kind = kind
      self.stagedPath = stagedPath
      self.baseHandle = baseHandle
      self.reimport = reimport
      self.call = call
    }

    /// The content folder when the request names one.
    var targetParent: ItemIdentifier? { targetDestination.parentIdentifier }
  }

  /// What `upload` answered and where the call started, so the engine applies
  /// only a name or parent the call asked to change.
  struct UploadOutcome: Sendable {
    let row: StoredItem
    let baseName: String
    let baseDestination: ItemDestination
  }

  struct Waiter {
    let continuation: CheckedContinuation<StoredItem, any Error>
    var lastProgress: Date
  }

  struct Run {
    let id: UUID
    /// The name this transfer uploads under: the staging clone's for a saved
    /// edit, the item's for a creation.
    let name: String
    /// The user's file name, which the Transfers rows show instead of a staging
    /// clone's name.
    let displayName: String
    let stamp: UploadStamp
    /// This run is an SDK-resumed transfer. Its task ends from the SDK's
    /// `.finished` event, never from cancellation.
    let isResumed: Bool
    let task: Task<Result<StoredItem?, any Error>, Never>
    let token: MegaUploadToken?
    let path: URL?
    let mega: any MegaProtocol
    var sinks: [UUID: @Sendable (MegaTransferProgress) -> Void] = [:]
    var waiters: [UUID: Waiter] = [:]
    var lastProgress: Date
    var lastTransferred: Int64
    var total: Int64
    let resumedFrom: Int64?
  }

  /// The transfer a resumed run waits on, kept beside the run so an SDK finish
  /// still ends it after a newer save has taken the item's slot.
  struct ResumedRun {
    let id: UUID
    let claim: UUID
    let call: Call
    let signal: AsyncStream<Void>.Continuation
  }

  /// What the debug socket reports about one upload, for UPLOAD-18's byte
  /// evidence and UPLOAD-4's progress.
  struct ResumedInfo {
    let name: String
    var transferred: Int64
    let total: Int64
    /// The bytes the SDK had already sent when it resumed the transfer.
    let initialBytes: Int64
    var running: Bool
  }

  /// A change without content gets this long before its call fails. The request
  /// itself carries on (ADR-0012).
  static let contentlessTimeout: TimeInterval = 10
  /// An upload with no progress for this long fails its call; the SDK carries on.
  static let uploadIdleTimeout: TimeInterval = 30
  /// A creation no call picks up within this long goes to the Rubbish Bin.
  static let strayLifetime: TimeInterval = 24 * 60 * 60

  let storeURL: URL
  let stagingURL: URL
  let clock: any KumoClock
  let pending: PendingWork
  let claims: UploadClaims
  let logger: KumoLogger?
  let callbacks: AccountWriteCallbacks
  let sleepPrevention: any UploadSleepPrevention
  let notifier: any Notifying
  let fileProvider: any FileProviderManaging
  let domainIdentifier: String
  let staging: AccountStaging
  /// Finished and cancelled transfers for the window's 24-hour history.
  let history: TransferHistory
  /// The cloud versions waiting for their copy's on-disk rename.
  var publicationTasks: [ItemIdentifier: Task<Void, Never>] = [:]
  /// The feed hold each pending cloud version owns until publication.
  var cloudHolds: [ItemIdentifier: UUID] = [:]
  /// Items whose copy is being committed, so a newer save or a delete waits
  /// for the row instead of racing the older copy.
  var committing: Set<ItemIdentifier> = []
  var commitWaiters: [ItemIdentifier: [CheckedContinuation<Void, Never>]] = [:]
  /// The package builds running now, so a save inside a package waits instead
  /// of committing into the tree the build is replacing (ADR-0005, CONF-9).
  var packageBuilds: [ItemIdentifier: Task<StoredItem, any Error>] = [:]
  /// The rows the package builds placed, for the saves they took over.
  var packageResolved: [ItemIdentifier: StoredItem] = [:]
  /// The items whose current upload made the Conflicted copy. The row's
  /// lifetime flag cannot stand in: a later save of the copy is an ordinary
  /// save whose rename still applies.
  var committedConflict: Set<ItemIdentifier> = []
  #if KUMO_DEBUG
    /// The staged run's stop point, for CONF-2's deterministic edit.
    var stopPoints: DebugStopPoints?
  #endif
  var accountEmail: String?
  /// The Account's client, kept for work that outlives a call: the cloud
  /// version's publication after its copy's rename.
  var mega: (any MegaProtocol)?
  var running: [ItemIdentifier: Run] = [:]
  /// The row a superseded call can answer with when the newer run already
  /// committed and left no run behind.
  var completed: [ItemIdentifier: StoredItem] = [:]
  /// Claims started from a store marker before the SDK says whether it resumed
  /// the transfer. Their held changes are released once resume settles.
  var primed: [ItemIdentifier: UUID] = [:]
  var resumedStartWaiters: [ItemIdentifier: [CheckedContinuation<Void, Never>]] = [:]
  var resumedRuns: [String: ResumedRun] = [:]
  var resumedInfo: [ItemIdentifier: ResumedInfo] = [:]
  var resumedObserver: Task<Void, Never>?
  var observedMega: ObjectIdentifier?
  var strayTasks: [ItemIdentifier: Task<Void, Never>] = [:]

  init(  // NOSONAR: the engine's collaborators travel together.
    storeURL: URL,
    stagingURL: URL,
    domainIdentifier: String,
    clock: any KumoClock,
    pending: PendingWork,
    claims: UploadClaims,
    logger: KumoLogger? = nil,
    callbacks: AccountWriteCallbacks,
    sleepPrevention: any UploadSleepPrevention = NoUploadSleepPrevention(),
    notifier: any Notifying = NoNotifications(),
    fileProvider: any FileProviderManaging,
    staging: AccountStaging,
    history: TransferHistory = TransferHistory()
  ) {
    self.storeURL = storeURL
    self.stagingURL = stagingURL
    self.domainIdentifier = domainIdentifier
    self.clock = clock
    self.pending = pending
    self.claims = claims
    self.logger = logger
    self.callbacks = callbacks
    self.sleepPrevention = sleepPrevention
    self.notifier = notifier
    self.fileProvider = fileProvider
    self.staging = staging
    self.history = history
  }

  func setAccountEmail(_ email: String?) {
    accountEmail = email
  }

  /// Forgets the rows this process answered from a store that is being rebuilt.
  /// Their identifiers are gone, so answering one would hand the system an item
  /// the new store does not hold (ADR-0003, CONF-12).
  func forgetStore() {
    completed.removeAll()
    committedConflict.removeAll()
    packageResolved.removeAll()
  }

  func setMega(_ client: any MegaProtocol) {
    mega = client
  }

  /// Registers an item whose copy is being committed.
  func beginCommit(_ item: ItemIdentifier) {
    committing.insert(item)
  }

  /// Ends the registration and lets the waiters through.
  func endCommit(_ item: ItemIdentifier) {
    committing.remove(item)
    for waiter in commitWaiters.removeValue(forKey: item) ?? [] {
      waiter.resume()
    }
  }

  /// Runs a copy's commit with the item registered, so a newer save or a
  /// delete waits for its row instead of racing the copy.
  func commitRegistered(
    _ item: ItemIdentifier,
    _ body: () async throws -> StoredItem
  ) async rethrows -> StoredItem {
    beginCommit(item)
    do {
      let row = try await body()
      endCommit(item)
      return row
    } catch {
      endCommit(item)
      throw error
    }
  }

  /// Waits until no copy of the item is being committed.
  func awaitCommit(_ item: ItemIdentifier) async {
    while committing.contains(item) {
      await withCheckedContinuation { continuation in
        commitWaiters[item, default: []].append(continuation)
      }
    }
  }

  /// Records a creation before the extension clones its content, or returns the
  /// row already recorded for this template identifier (ADR-0003). A finished
  /// creation no call claimed is answered by its marker's identifier without
  /// writing an item.
  ///
  /// The identifier joins the store's used set here, before anything MEGA
  /// answers: it is minted for this store, so a rebuilt store must never read it
  /// as an identifier of the one it replaced (CONF-12).
  ///
  /// A `.deletionConflicted` creation carries the deleted item's identifier in
  /// its template and may name a folder MEGA deleted too: the folder comes back
  /// from its tombstone and the item keeps the identifier Finder knows
  /// (ADR-0005, CONF-7).
  func beginCreation(
    template: String,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    deletionConflicted: Bool = false,
    mega: (any MegaProtocol)? = nil
  ) async throws -> PendingUpload {
    let reader = ItemStoreReader(url: storeURL)
    var parent = parent
    if let named = parent, try reader.item(named) == nil, let mega,
      let restored = try await AccountRemovedItems.restoreFolder(
        named, storeURL: storeURL, mega: mega, now: clock.now)
    {
      // The folder comes back, or is the one a second writer already made, so
      // the pending row names the identifier the store actually holds.
      await callbacks.storeDidChange()
      parent = restored.identifier
    }
    try validateParent(parent, reader: reader)
    guard !name.isEmpty else { throw UploadFailure.itemMissing }
    let writer = try ItemStoreWriter(url: storeURL)
    if let committed = try reader.createdItem(templateIdentifier: template),
      let row = try reader.item(committed)
    {
      // The creation committed before its completion reached the system.
      return PendingUpload(
        identifier: committed,
        templateIdentifier: template,
        parent: row.parent,
        name: row.name,
        kind: row.kind,
        createdAt: row.creationDate
      )
    }
    if let unclaimed = try reader.unclaimedUpload(templateIdentifier: template) {
      return PendingUpload(
        identifier: unclaimed.identifier,
        templateIdentifier: template,
        parent: unclaimed.parent,
        name: unclaimed.node.name,
        kind: unclaimed.node.kind,
        createdAt: unclaimed.completedAt
      )
    }
    if (try reader.createdItem(templateIdentifier: template)) != nil {
      try writer.deleteCreatedItem(templateIdentifier: template)
    }
    var identifier = ItemIdentifier.random()
    if deletionConflicted, kind == .folder,
      let restored = try? reader.item(named: name, parent: parent)
    {
      // The folder is already back, because another create restored it or a
      // second writer made it. Answer that row instead of creating or merging
      // it again (ADR-0005, CONF-7).
      identifier = restored.identifier
    } else if deletionConflicted, let templateIdentifier = ItemIdentifier(hex: template) {
      if (try? reader.item(templateIdentifier)) != nil {
        // MEGA deleted the item before its feed reached the store: forget the
        // dead row now, with its path, so the create can keep its identifier.
        try writer.deleteItemRows(identifier: templateIdentifier, now: clock.now)
        identifier = templateIdentifier
      } else if (try? reader.removedItem(templateIdentifier)) != nil {
        // The deleted item's identifier keeps Finder's item and the new file's
        // parent identifier valid (ADR-0005, CONF-7).
        identifier = templateIdentifier
      }
    }
    return try writer.beginUpload(
      identifier: identifier,
      templateIdentifier: template,
      parent: parent,
      name: name,
      kind: kind,
      now: clock.now
    )
  }
  /// Uploads one item and completes only once MEGA has the change and the row
  /// is written. A content edit stages its clone and commits by a server-side
  /// copy (ADR-0012); a creation and a folder take the direct path.
  func upload(
    _ request: UploadRequest,
    mega: any MegaProtocol,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> UploadOutcome {
    // A save: Finder's base version is what the conflict checks compare with
    // MEGA. An upload without one (a creation's replay) keeps the direct path.
    // A re-import's edit has no base either, and still stages like a save: its
    // bytes become the Conflicted copy (ADR-0005, CONF-12).
    if request.template == nil, request.kind == .file, request.stagedPath != nil,
      request.baseHandle != nil || request.reimport
    {
      return try await uploadEdit(request, mega: mega, progress: progress)
    }
    return try await uploadDirect(request, mega: mega, progress: progress)
  }

  // swiftlint:disable cyclomatic_complexity function_body_length
  /// The direct path: a creation or a folder uploads into its own folder and
  /// commits the row once MEGA has the node.
  private func uploadDirect(
    _ request: UploadRequest,
    mega: any MegaProtocol,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> UploadOutcome {
    let claim = try await claimUnclaimedIfSameContent(request, mega: mega)
    var staleMarker: UnclaimedUpload?
    switch claim {
    case .same(let marker):
      if let row = completed[request.item] {
        return UploadOutcome(
          row: row,
          baseName: marker.node.name,
          baseDestination: marker.inTrash ? .trash : .parent(marker.parent)
        )
      }
    case .stale(let marker):
      staleMarker = marker
    case .none:
      break
    }
    if case .none = claim,
      let committed = try committedCreation(
        item: request.item, template: request.template, stagedPath: request.stagedPath)
    {
      // The system bounced the Mac's file to a free name, and the replay carries
      // the name the creation was first asked under. Kumo committed the bounced
      // name, so a replay under the original name is no rename (CONF-10). Any
      // other name is one the Mac changed since the commit (UPLOAD-1). The parent
      // always comes from the row, so a replay under a new parent still moves it.
      var bounced = false
      if let template = request.template,
        let original = try ItemStoreReader(url: storeURL).createdOriginalName(
          templateIdentifier: template)
      {
        bounced =
          original.utf8.elementsEqual(request.name.utf8)
          && !committed.name.utf8.elementsEqual(request.name.utf8)
      }
      return UploadOutcome(
        row: committed,
        baseName: bounced ? request.name : committed.name,
        baseDestination: AccountEdits.currentDestination(committed)
      )
    }

    let reader = ItemStoreReader(url: storeURL)
    let priorStamp = try reader.pendingUpload(identifier: request.item)?.stamp
    var plan = try makeCall(request, marker: staleMarker, mega: mega)
    if staleMarker == nil,
      let adopted = try adoptCreationMEGAAlreadyHad(
        item: request.item,
        template: request.template,
        name: request.targetName,
        parent: request.targetParent,
        kind: request.kind,
        stagedPath: request.stagedPath
      )
    {
      return UploadOutcome(
        row: adopted,
        baseName: adopted.name,
        baseDestination: AccountEdits.currentDestination(adopted)
      )
    }

    if let pending = try ItemStoreReader(url: storeURL).pendingUpload(identifier: request.item),
      pending.collided, staleMarker == nil, request.template != nil
    {
      plan = try await freeCreationPlan(
        plan, request: request, pending: pending, mega: mega)
    } else if let merged = try await resolveCreationClash(
      plan: plan, request: request, marker: staleMarker, mega: mega)
    {
      return merged
    }
    if let existingRow = try ItemStoreReader(url: storeURL).item(request.item) {
      try await validateChangeClash(request: request, row: existingRow, mega: mega)
    }

    // The SDK may carry a transfer this process has not registered yet. Its
    // last durable stamp says what content it holds: the same bytes join it,
    // newer bytes stop it before this call starts another.
    if let path = plan.stagedPath, running[plan.item] == nil,
      mega.activeUploads().contains(where: { $0.path.path == path.path })
    {
      if priorStamp != plan.stamp {
        await mega.cancelActiveUpload(at: path)
      } else {
        await waitForResumedStart(plan.item)
        if running[plan.item] == nil {
          await mega.cancelActiveUpload(at: path)
        }
      }
    }

    // Every upload leaves a durable marker and the content its transfer
    // started from, so a crash during a new Version also makes resume
    // reconcile the tree (ADR-0012).
    try writePending(plan, request: request)

    if var run = running[plan.item], run.stamp == plan.stamp {
      run.sinks[request.call] = progress
      running[plan.item] = run
      let row = try await wait(
        item: plan.item, call: request.call, kind: plan.kind, mega: plan.mega,
        progress: progress)
      return UploadOutcome(
        row: row, baseName: run.name, baseDestination: plan.baseDestination)
    }
    let older = running[plan.item]
    // Take the older run out of the slot and install the newer run, whose
    // claim inherits the held changes, before any suspension. A cancelled
    // older task must never find itself current.
    running[plan.item] = nil
    if let older {
      // The older call's continuations now wait on the newer run.
      resume(older.waiters, result: .failure(UploadFailure.superseded))
    }
    // A newer save replaces the source file while the older transfer is still
    // reading it. The new run starts only once the SDK reports that transfer
    // finished, so its bytes cannot mix with the old ones.
    let release = older.map { old in
      Task {
        // A resumed run's task ends only when the SDK reports the transfer's
        // finish. Cancelling it would end an AsyncStream loop at once and let
        // the new upload start while the old transfer still reads the clone.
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
    let run = start(plan, callID: request.call, progress: progress, after: release)
    running[plan.item] = run
    let row = try await wait(
      item: plan.item, call: request.call, kind: plan.kind, mega: plan.mega,
      progress: progress)
    return UploadOutcome(
      row: row, baseName: plan.baseName, baseDestination: plan.baseDestination)
  }
  // swiftlint:enable cyclomatic_complexity function_body_length

  /// A marker whose staged clone is the same content is the call's own finished
  /// upload. Claim it and answer the row. A marker with other content is the
  /// previous save: it stays hidden while the new Version uploads over it.
  private enum MarkerClaim {
    case none
    case same(UnclaimedUpload)
    case stale(UnclaimedUpload?)
  }

  private func claimUnclaimedIfSameContent(
    _ request: UploadRequest,
    mega: any MegaProtocol
  ) async throws -> MarkerClaim {
    let reader = ItemStoreReader(url: storeURL)
    let templateMarker: UnclaimedUpload?
    if let template = request.template {
      templateMarker = try reader.unclaimedUpload(templateIdentifier: template)
    } else {
      templateMarker = nil
    }
    let marker = try templateMarker ?? reader.unclaimedUpload(identifier: request.item)
    guard let marker else { return .none }
    let stamp: UploadStamp?
    if request.kind == .file, let stagedPath = request.stagedPath {
      stamp = try sourceStamp(stagedPath)
    } else {
      stamp = nil
    }
    let same =
      request.kind == .folder
      || (stamp.map(marker.matches) ?? false)
    guard same else {
      return .stale(marker)
    }
    guard
      let row = try await claimWithRequestedFields(
        marker, request: request, mega: mega)
    else {
      return .stale(marker)
    }
    if let stagedPath = request.stagedPath {
      try? FileManager.default.removeItem(at: stagedPath)
    }
    completed[marker.identifier] = row
    await callbacks.storeDidChange()
    logger?.info(
      "app claimed a finished upload",
      .identifier(marker.identifier.hex),
      .identifier(row.handle.hex)
    )
    return .same(marker)
  }

  /// Claims a finished upload with MEGA's current node. A rename or move made
  /// by another writer while the marker waited is kept, unless this call asked
  /// for a name or parent of its own. A node MEGA no longer has drops the
  /// marker, so the call uploads the content again.
  private func claimWithRequestedFields(
    _ marker: UnclaimedUpload,
    request: UploadRequest,
    mega: any MegaProtocol
  ) async throws -> StoredItem? {
    let reader = ItemStoreReader(url: storeURL)
    let row = try reader.item(marker.identifier)
    let baselineName = row?.name ?? marker.node.name
    let baselineDestination =
      row.map(AccountEdits.currentDestination)
      ?? (marker.inTrash ? .trash : .parent(marker.parent))
    let currentNode: MegaNode
    do {
      currentNode = try await mega.node(marker.node.handle)
    } catch MegaError.nodeNotFound {
      try? ItemStoreWriter(url: storeURL).deleteUnclaimedUpload(identifier: marker.identifier)
      return nil
    }
    var node = currentNode
    var destination = destination(of: currentNode, reader: reader, marker: marker)
    if request.renames, request.name != baselineName, node.name != request.name {
      node = try await mega.rename(node.handle, to: request.name)
    }
    if request.moves, request.destination != baselineDestination {
      let target = try Self.target(
        request.destination, reader: reader, storeURL: storeURL)
      node = try await mega.move(node.handle, to: target.handle)
      destination = request.destination
    }
    return try ItemStoreWriter(url: storeURL).claimUnclaimedUpload(
      identifier: marker.identifier,
      node: node,
      parent: destination.parentIdentifier,
      inTrash: destination == .trash,
      now: clock.now
    )
  }

  /// The destination MEGA's node currently sits in, as the store names it.
  func destination(
    of node: MegaNode,
    reader: ItemStoreReader,
    marker: UnclaimedUpload
  ) -> ItemDestination {
    if node.parent == (try? reader.rubbishHandle()) {
      return .trash
    }
    if let parent = node.parent, let row = try? reader.item(handle: parent) {
      return .parent(row.identifier)
    }
    return marker.inTrash ? .trash : .parent(marker.parent)
  }

  /// Resolves one destination to MEGA's folder handle, the store's parent
  /// identifier and whether the row belongs in the Trash.
  static func target(
    _ destination: ItemDestination,
    reader: ItemStoreReader,
    storeURL _: URL
  ) throws -> AccountEdits.Target {
    let root = try reader.rootHandle()
    let rubbish = try reader.rubbishHandle()
    return try AccountEdits.target(
      destination, reader: reader, rootHandle: root, rubbishHandle: rubbish)
  }

  func sourceStamp(_ path: URL) throws -> UploadStamp {
    guard
      let attributes = try? FileManager.default.attributesOfItem(atPath: path.path),
      let size = (attributes[.size] as? NSNumber)?.int64Value
    else {
      throw UploadFailure.invalidStagingPath
    }
    return UploadStamp(
      size: size,
      modified: attributes[.modificationDate] as? Date
    )
  }

  private func makeCall(
    _ request: UploadRequest,
    marker: UnclaimedUpload?,
    mega: any MegaProtocol
  ) throws -> Call {
    let item = request.item
    let reader = ItemStoreReader(url: storeURL)
    let existing = try reader.item(item)
    if request.kind == .file, existing == nil,
      (try reader.pendingUpload(identifier: item)) == nil,
      marker == nil
    {
      throw UploadFailure.itemMissing
    }
    let targetDestination: ItemDestination
    let targetName: String
    let baseDestination: ItemDestination
    let baseName: String
    if let existing {
      targetDestination = AccountEdits.currentDestination(existing)
      targetName = existing.name
      baseDestination = targetDestination
      baseName = existing.name
    } else if let marker {
      targetDestination = marker.inTrash ? .trash : .parent(marker.parent)
      targetName = marker.node.name
      baseDestination = targetDestination
      baseName = marker.node.name
    } else {
      let destination = try Self.creationDestination(request, reader: reader)
      try validateTarget(destination, reader: reader)
      targetDestination = destination
      targetName = request.targetName
      baseDestination = destination
      baseName = request.targetName
    }
    let target = try Self.target(
      targetDestination, reader: reader, storeURL: storeURL)
    let stamp: UploadStamp
    if request.kind == .file {
      guard let stagedPath = request.stagedPath else { throw UploadFailure.invalidStagingPath }
      guard
        stagedPath.deletingLastPathComponent().standardizedFileURL
          == stagingURL.standardizedFileURL,
        stagedPath.lastPathComponent == item.hex
      else {
        throw UploadFailure.invalidStagingPath
      }
      stamp = try sourceStamp(stagedPath)
    } else {
      stamp = .folder
    }
    return Call(
      item: item,
      template: request.template,
      targetDestination: targetDestination,
      parentHandle: target.handle,
      targetName: targetName,
      baseName: baseName,
      baseDestination: baseDestination,
      kind: request.kind,
      stagedPath: request.stagedPath,
      stamp: stamp,
      oldHandle: marker?.node.handle ?? existing?.handle,
      rowHandle: existing?.handle,
      mega: mega,
      stagedEdit: nil,
      baseHandle: request.baseHandle,
      reimport: request.reimport,
      requestName: request.name,
      requestDestination: request.destination,
      renames: request.renames,
      moves: request.moves
    )
  }

  private func validateTarget(
    _ destination: ItemDestination,
    reader: ItemStoreReader
  ) throws {
    switch destination {
    case .trash:
      guard try reader.rubbishHandle() != nil else {
        throw UploadFailure.trashUnavailable
      }
    case .parent(let parent):
      try validateParent(parent, reader: reader)
    }
  }

  /// Records the pending row with the stamp of the content this transfer is
  /// about to send. A resumed transfer keeps that stamp even after the
  /// extension re-clones the file.
  private func writePending(_ plan: Call, request: UploadRequest) throws {
    // A staged edit's marker names the item, not the staging folder: a resume
    // claims the item's final node, and the staged record names its own node.
    let destination = plan.stagedEdit == nil ? plan.targetDestination : plan.baseDestination
    let parent: ItemIdentifier?
    if case .parent(let value) = destination {
      parent = value
    } else {
      parent = nil
    }
    _ = try ItemStoreWriter(url: storeURL).beginUpload(
      identifier: plan.item,
      templateIdentifier: request.template,
      parent: parent,
      name: plan.stagedEdit == nil ? plan.targetName : plan.baseName,
      kind: plan.kind,
      stamp: plan.kind == .file ? plan.stamp : nil,
      now: clock.now
    )
  }

}

extension ItemDestination {
  /// The stored folder identifier, or nil for the root and the Trash.
  var parentIdentifier: ItemIdentifier? {
    if case .parent(let identifier) = self { return identifier }
    return nil
  }
}
