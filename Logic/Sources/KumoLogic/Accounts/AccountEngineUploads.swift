import Foundation

/// Everything one upload call hands its body. The public `upload` signature
/// keeps its named arguments; the plan keeps the private body under the
/// complexity limits.
private struct UploadPlan: Sendable {
  let item: ItemIdentifier
  let template: String?
  let parent: ItemIdentifier?
  let name: String
  let destination: ItemDestination?
  let targetParent: ItemIdentifier?
  let targetDestination: ItemDestination?
  let targetName: String?
  let kind: MegaNodeKind
  let stagedPath: URL?
  let baseVersion: SocketItemVersion?
  let options: AccountEngine.UploadOptions
}

extension AccountEngine {
  /// Records a creation before the extension clones its content, and returns
  /// the row for a template identifier already recorded. The system's replayed
  /// `createItem` therefore finds the identifier it minted before the crash
  /// (ADR-0003).
  public func beginCreation(
    template: String,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    deletionConflicted: Bool = false
  ) async throws -> PendingUpload {
    guard let mega, record != nil else { throw UploadFailure.notSignedIn }
    return try await uploads.beginCreation(
      template: template,
      parent: parent,
      name: name,
      kind: kind,
      deletionConflicted: deletionConflicted,
      mega: mega
    )
  }

  public struct UploadOptions: Sendable {
    public let call: UUID
    /// True only when the call itself asked for the name or the parent to
    /// change. A retry that carries the row's values asks for neither.
    public let renames: Bool
    public let moves: Bool
    public let progress: @Sendable (MegaTransferProgress) -> Void

    public init(
      call: UUID = UUID(),
      renames: Bool = true,
      moves: Bool = true,
      progress: @escaping @Sendable (MegaTransferProgress) -> Void = { _ in
        // The caller does not need this upload's byte counts.
      }
    ) {
      self.call = call
      self.renames = renames
      self.moves = moves
      self.progress = progress
    }
  }

  /// Uploads one item through this Account's MEGA client. The answer carries
  /// the committed row, whose handle is the new content version (ADR-0012).
  public func upload(  // NOSONAR: the upload fields travel together.
    item: ItemIdentifier,
    template: String?,
    parent: ItemIdentifier?,
    name: String,
    destination: ItemDestination? = nil,
    targetParent: ItemIdentifier? = nil,
    targetDestination: ItemDestination? = nil,
    targetName: String? = nil,
    kind: MegaNodeKind,
    stagedPath: URL?,
    baseVersion: SocketItemVersion? = nil,
    options: UploadOptions = UploadOptions()
  ) async throws -> StoredItem {
    do {
      let row = try await performUpload(
        UploadPlan(
          item: item,
          template: template,
          parent: parent,
          name: name,
          destination: destination,
          targetParent: targetParent,
          targetDestination: targetDestination,
          targetName: targetName,
          kind: kind,
          stagedPath: stagedPath,
          baseVersion: baseVersion,
          options: options
        ))
      try? ItemStoreWriter(url: storeURL(for: domainIdentifier))
        .clearFailure(identifier: item)
      return row
    } catch {
      await noteFailure(
        item: item, name: name, stagedPath: stagedPath, kind: kind,
        call: options.call, error: error)
      throw error
    }
  }

  // The upload's conflict checks, exposure rename and staging order stay in one
  // place so a failure leaves the same markers ADR-0012 describes.
  // swiftlint:disable:next function_body_length
  private func performUpload(_ plan: UploadPlan) async throws -> StoredItem {
    let item = plan.item
    let template = plan.template
    let parent = plan.parent
    let name = plan.name
    let destination = plan.destination
    let targetParent = plan.targetParent
    let targetDestination = plan.targetDestination
    let targetName = plan.targetName
    let kind = plan.kind
    let stagedPath = plan.stagedPath
    let baseVersion = plan.baseVersion
    let options = plan.options
    guard let mega, record != nil else { throw UploadFailure.notSignedIn }
    try clearCancelGate(item: item, stagedPath: stagedPath, kind: kind)
    let requestedDestination = destination ?? .parent(parent)
    let baseHandle = baseVersion.flatMap { AccountUploads.contentHandle($0) }
    var firstCheckConflict = false
    if template == nil, kind == .file, let stagedPath, baseHandle != nil {
      // The first check, before the exposure rename changes MEGA's file
      // (ADR-0005, CONF-15). A save carries Finder's base version; a creation
      // retry has none and takes the direct path.
      switch try await uploads.checkConflict(
        item: item, base: baseHandle, stagedPath: stagedPath, mega: mega)
      {
      case .missing:
        // MEGA deleted the file forever: nothing can take the save, so Kumo
        // keeps the Mac's file untouched and the system re-creates it
        // (ADR-0005, CONF-7).
        await uploads.discardStagedEdit(item: item, mega: mega)
        throw UploadFailure.noSuchItem
      case .sameContent(let cloud):
        let row = try await uploads.completeSameContent(
          item: item, cloud: cloud, stagedPath: stagedPath, mega: mega)
        // The content is already MEGA's; a rename or move in the same save
        // still applies.
        let current = AccountEdits.currentDestination(row)
        let wantsRename = options.renames && !MacName.bytesEqual(row.name, name)
        let wantsMove = options.moves && current != requestedDestination
        guard wantsRename || wantsMove else { return row }
        return try await edits.change(
          item: item,
          name: wantsRename ? name : row.name,
          destination: wantsMove ? requestedDestination : current,
          mega: mega
        )
      case .conflict:
        // The item's own file is the cloud version now; renaming it would
        // break "the cloud version keeps the original name" (ADR-0005). The
        // copy gets a free name anyway, so no exposure rename is needed.
        firstCheckConflict = true
      case .none:
        break
      }
    }
    if !firstCheckConflict, options.renames, template == nil, kind == .file,
      stagedPath != nil
    {
      // A rename onto a taken name is refused here, before the exposure rename
      // below changes MEGA's file (CONF-15).
      try await uploads.refuseClashBeforeExposureRename(
        item: item, name: name, destination: requestedDestination, moves: options.moves,
        mega: mega)
    }
    // A save whose name the SDK's lookup would hit on another file renames its
    // file first, so the upload can only find the file itself (CONF-15). A
    // conflict skips it: the file it would rename is the cloud version.
    let renamed =
      firstCheckConflict
      ? nil
      : try await uploads.renameExposedSave(
        item: item, template: template, kind: kind, stagedPath: stagedPath, mega: mega,
        edits: edits)
    let uploadName = renamed.map { options.renames ? name : $0.name } ?? name
    let outcome = try await uploads.upload(
      AccountUploads.UploadRequest(
        item: item,
        template: template,
        parent: parent,
        name: uploadName,
        destination: requestedDestination,
        renames: options.renames,
        moves: options.moves,
        targetParent: targetParent,
        targetDestination: targetDestination,
        targetName: renamed?.name ?? targetName,
        kind: kind,
        stagedPath: stagedPath,
        baseHandle: baseHandle,
        call: options.call
      ),
      mega: mega,
      progress: options.progress
    )
    let row = outcome.row
    // The call changes a name or parent only when it asked for one relative to
    // where it started. A retry that carries row values therefore keeps a
    // newer state another writer made while the upload waited.
    let finalName =
      options.renames && !MacName.bytesEqual(uploadName, outcome.baseName)
      ? uploadName : row.name
    let currentDestination = AccountEdits.currentDestination(row)
    let finalDestination =
      options.moves && requestedDestination != outcome.baseDestination
      ? requestedDestination : currentDestination
    guard !MacName.bytesEqual(finalName, row.name) || finalDestination != currentDestination
    else { return row }
    return try await edits.change(
      item: row.identifier,
      name: finalName,
      destination: finalDestination,
      mega: mega
    )
  }

  /// Applies the changes an upload's claim held, after its row was committed
  /// or its call failed.
  func releaseHeldUploadChanges(_ changes: [MegaNodeChange]) {
    changeApplier?.releaseHeld(changes)
  }

  /// The uploads this Account is running, including the bytes an SDK resumed
  /// transfer started from. Kumo Dev's debug socket reads it.
  public func uploadStates() async -> [UploadState] {
    await uploads.uploadStates()
  }

  /// Caps the SDK's upload speed for UPLOAD-4 and UPLOAD-18.
  public func setUploadSpeedLimit(_ bytesPerSecond: Int64) -> Bool {
    mega?.setUploadSpeedLimit(bytesPerSecond) ?? false
  }

  #if KUMO_DEBUG
    /// Caps the SDK's download speed, so TRANSFER-5 can cancel a download that
    /// is still running.
    public func setDownloadSpeedLimit(_ bytesPerSecond: Int64) -> Bool {
      mega?.setDownloadSpeedLimit(bytesPerSecond) ?? false
    }
  #endif

  #if KUMO_DEBUG
    /// Arms a named stop point, waits until the work reaches it, and releases
    /// it. Kumo Dev's debug socket drives these for CONF-2.
    public func armStopPoint(_ point: String) async {
      await uploads.armStopPoint(point)
    }

    public func waitForStopPoint(_ point: String, timeout: TimeInterval) async -> Bool {
      await uploads.waitForStopPoint(point, timeout: timeout)
    }

    public func releaseStopPoint(_ point: String) async {
      await uploads.releaseStopPoint(point)
    }

    /// The engine's stop points, so shutdown can release every held point.
    public nonisolated var debugStopPoints: DebugStopPoints {
      stopPoints
    }
  #endif

  public func sweepStrayUploads() async {
    guard let mega else { return }
    await uploads.sweepStrays(mega: mega)
  }

  /// Deletes the staged nodes no edit can claim any more. Resume, sign-in and
  /// every catch-up run it (UPLOAD-19).
  public func cleanupStaging() async {
    guard let mega else { return }
    await uploads.cleanupStaging(mega: mega)
  }

  /// Stops the SDK clients and commits their transfer caches before the app
  /// exits, so an unfinished upload resumes on the next start.
  public func shutdown() async {
    cancelReimportRetries()
    #if KUMO_DEBUG
      stopPoints.releaseAll()
    #endif
    // Stop the read-aheads and delete their caches before the SDK goes, so a
    // quit never leaves streamed bytes behind (ADR-0018).
    await streaming.deleteAllCaches()
    await uploads.cancelPublications()
    await uploads.stopObserving()
    // The SDK is going away, so no `NULL` will end a reload still awaited.
    failReloadWaiters(ReloadError.shutDown)
    mega?.shutdown()
  }
}
