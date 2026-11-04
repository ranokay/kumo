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
  /// What the staged clone was when the call arrived. An APFS clone keeps the
  /// source's modification time; replacing it changes the inode but keeps the
  /// date, so the date and size tell a replay from a newer save.
  struct SourceStamp: Sendable, Equatable {
    let size: Int64
    let modified: Date?

    static let folder = SourceStamp(size: -1, modified: nil)

    /// A clone of the same source keeps its modification date. Filesystem
    /// timestamp rounding differs from the reported attribute's precision, so
    /// a replay matches within one second; a new save is past that.
    static func == (lhs: SourceStamp, rhs: SourceStamp) -> Bool {
      guard lhs.size == rhs.size else { return false }
      switch (lhs.modified, rhs.modified) {
      case (nil, nil): return true
      case (let left?, let right?): return abs(left.timeIntervalSince(right)) <= 1
      default: return false
      }
    }
  }

  /// Everything one run needs. It also carries the MEGA client, so a run never
  /// reads an engine field after its caller returns.
  struct Call: Sendable {
    let item: ItemIdentifier
    let template: String?
    /// The folder the content uploads into, and the name it uploads under.
    let targetParent: ItemIdentifier?
    let parentHandle: MegaHandle
    let targetName: String
    let kind: MegaNodeKind
    let stagedPath: URL?
    let stamp: SourceStamp
    let oldHandle: MegaHandle?
    let mega: any MegaProtocol
  }

  struct UploadRequest: Sendable {
    let item: ItemIdentifier
    let template: String?
    /// What the call asks the item to be after the upload.
    let parent: ItemIdentifier?
    let name: String
    /// Where the content goes. A saved edit uploads over the row's own name and
    /// parent, so a rename never becomes a new file.
    let targetParent: ItemIdentifier?
    let targetName: String
    let kind: MegaNodeKind
    let stagedPath: URL?
    let call: UUID

    init(
      item: ItemIdentifier,
      template: String?,
      parent: ItemIdentifier?,
      name: String,
      targetParent: ItemIdentifier? = nil,
      targetName: String? = nil,
      kind: MegaNodeKind,
      stagedPath: URL?,
      call: UUID
    ) {
      self.item = item
      self.template = template
      self.parent = parent
      self.name = name
      self.targetParent = targetParent ?? parent
      self.targetName = targetName ?? name
      self.kind = kind
      self.stagedPath = stagedPath
      self.call = call
    }
  }

  struct Waiter {
    let continuation: CheckedContinuation<StoredItem, any Error>
    var lastProgress: Date
  }

  struct Run {
    let id: UUID
    let name: String
    let stamp: SourceStamp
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
  let notifications: any NotificationRecording
  var accountEmail: String?
  var running: [ItemIdentifier: Run] = [:]
  /// The row a superseded call can answer with when the newer run already
  /// committed and left no run behind.
  var completed: [ItemIdentifier: StoredItem] = [:]
  /// Claims started from a store marker before the SDK says whether it resumed
  /// the transfer. Their held changes are released once resume settles.
  var primed: [ItemIdentifier: UUID] = [:]
  var resumedWaiters: [ItemIdentifier: CheckedContinuation<Result<MegaNode, MegaError>, Never>] =
    [:]
  var resumedInfo: [ItemIdentifier: ResumedInfo] = [:]
  var resumedObserver: Task<Void, Never>?
  var strayTasks: [ItemIdentifier: Task<Void, Never>] = [:]

  init(
    storeURL: URL,
    stagingURL: URL,
    clock: any KumoClock,
    pending: PendingWork,
    claims: UploadClaims,
    logger: KumoLogger? = nil,
    callbacks: AccountWriteCallbacks,
    sleepPrevention: any UploadSleepPrevention = NoUploadSleepPrevention(),
    notifications: any NotificationRecording = NoNotifications()
  ) {
    self.storeURL = storeURL
    self.stagingURL = stagingURL
    self.clock = clock
    self.pending = pending
    self.claims = claims
    self.logger = logger
    self.callbacks = callbacks
    self.sleepPrevention = sleepPrevention
    self.notifications = notifications
  }

  func setAccountEmail(_ email: String?) {
    accountEmail = email
  }

  /// Records a creation before the extension clones its content, or returns the
  /// row already recorded for this template identifier (ADR-0003). A finished
  /// creation no call claimed is answered by its marker's identifier without
  /// writing an item.
  func beginCreation(
    template: String,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind
  ) throws -> PendingUpload {
    let reader = ItemStoreReader(url: storeURL)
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
    return try writer.beginUpload(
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
  func upload(
    _ request: UploadRequest,
    mega: any MegaProtocol,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> StoredItem {
    let claim = try await claimUnclaimedIfSameContent(request, mega: mega)
    if claim == .same {
      if let row = completed[request.item] {
        return row
      }
    }
    if claim != .stale,
      let committed = try committedCreation(
        item: request.item, template: request.template, stagedPath: request.stagedPath)
    {
      return committed
    }
    let plan = try makeCall(request, mega: mega)
    if let adopted = try adoptCreationMEGAAlreadyHad(
      item: request.item,
      template: request.template,
      name: request.targetName,
      parent: request.targetParent,
      kind: request.kind,
      stagedPath: request.stagedPath
    ) {
      return adopted
    }
    if var run = running[plan.item], run.stamp == plan.stamp {
      run.sinks[request.call] = progress
      running[plan.item] = run
      return try await wait(
        item: plan.item, call: request.call, kind: plan.kind, progress: progress)
    }
    let older = running[plan.item]
    // Take the older run out of the slot and install the newer run, whose
    // claim inherits the held changes, before any suspension. A cancelled
    // older task must never find itself current.
    running[plan.item] = nil
    let run = start(plan, callID: request.call, progress: progress)
    running[plan.item] = run
    if let older {
      // The older call's continuations now wait on the newer run.
      resume(older.waiters, result: .failure(UploadFailure.superseded))
      // A newer save replaces the source file while the older transfer is
      // still reading it. Stop that transfer in the SDK, resumed or not.
      older.task.cancel()
      if let token = older.token {
        await older.mega.cancelUpload(as: token)
      } else if let path = older.path {
        await older.mega.cancelActiveUpload(at: path)
      }
    }
    return try await wait(
      item: plan.item, call: request.call, kind: plan.kind, progress: progress)
  }

  /// A marker whose staged clone is the same content is the call's own finished
  /// upload. Claim it and answer the row. A marker with other content is the
  /// previous save: claim it so the new upload has a base, then upload over it.
  private enum MarkerClaim {
    case none
    case same
    case stale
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
    let stamp: SourceStamp?
    if request.kind == .file, let stagedPath = request.stagedPath {
      stamp = try sourceStamp(stagedPath)
    } else {
      stamp = nil
    }
    let same =
      request.kind == .folder
      || marker.matches(size: stamp?.size, modified: stamp?.modified)
    guard same else {
      // Keep the finished save visible before the new Version uploads over it.
      if let row = try ItemStoreWriter(url: storeURL).claimUnclaimedUpload(
        identifier: marker.identifier, now: clock.now)
      {
        completed[marker.identifier] = row
        await callbacks.storeDidChange()
      }
      return .stale
    }
    guard
      let row = try await claimWithRequestedFields(
        marker, request: request, mega: mega)
    else {
      return .none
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
    return .same
  }

  /// A retry can carry a rename or a move the finished upload never saw. Apply
  /// it on MEGA first, then claim the row once, so the item has one journal
  /// entry and never names a state MEGA does not have.
  private func claimWithRequestedFields(
    _ marker: UnclaimedUpload,
    request: UploadRequest,
    mega: any MegaProtocol
  ) async throws -> StoredItem? {
    var node = marker.node
    if node.name != request.name {
      node = try await mega.rename(node.handle, to: request.name)
    }
    if marker.parent != request.parent {
      let reader = ItemStoreReader(url: storeURL)
      let handle: MegaHandle
      if let parent = request.parent {
        guard let row = try reader.item(parent), row.kind == .folder else {
          throw UploadFailure.notAFolder
        }
        handle = row.handle
      } else {
        guard let root = try reader.rootHandle() else { throw UploadFailure.notAFolder }
        handle = root
      }
      node = try await mega.move(node.handle, to: handle)
    }
    return try ItemStoreWriter(url: storeURL).claimUnclaimedUpload(
      identifier: marker.identifier,
      node: node,
      parent: request.parent,
      now: clock.now
    )
  }

  func sourceStamp(_ path: URL) throws -> SourceStamp {
    guard
      let attributes = try? FileManager.default.attributesOfItem(atPath: path.path),
      let size = (attributes[.size] as? NSNumber)?.int64Value
    else {
      throw UploadFailure.invalidStagingPath
    }
    return SourceStamp(
      size: size,
      modified: attributes[.modificationDate] as? Date
    )
  }

  // The socket request carries the call's fields one by one.
  // swiftlint:disable:next function_body_length
  private func makeCall(
    _ request: UploadRequest,
    mega: any MegaProtocol
  ) throws -> Call {
    let item = request.item
    let reader = ItemStoreReader(url: storeURL)
    try validateParent(request.targetParent, reader: reader)
    let existing = try reader.item(item)
    if request.kind == .file, existing == nil,
      (try reader.pendingUpload(identifier: item)) == nil
    {
      throw UploadFailure.itemMissing
    }
    let parentHandle: MegaHandle
    if let target = request.targetParent {
      guard let row = try reader.item(target), row.kind == .folder else {
        throw UploadFailure.notAFolder
      }
      parentHandle = row.handle
    } else {
      guard let root = try reader.rootHandle() else { throw UploadFailure.notAFolder }
      parentHandle = root
    }
    let stamp: SourceStamp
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
    // Every upload leaves a durable marker, so a crash during a new Version
    // also makes resume reconcile the tree (ADR-0012).
    _ = try ItemStoreWriter(url: storeURL).beginUpload(
      identifier: item,
      templateIdentifier: request.template,
      parent: request.targetParent,
      name: request.targetName,
      kind: request.kind,
      now: clock.now
    )
    return Call(
      item: item,
      template: request.template,
      targetParent: request.targetParent,
      parentHandle: parentHandle,
      targetName: request.targetName,
      kind: request.kind,
      stagedPath: request.stagedPath,
      stamp: stamp,
      oldHandle: existing?.handle,
      mega: mega
    )
  }
}
