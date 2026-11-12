import Foundation

extension AccountEngine {
  /// Records a creation before the extension clones its content, and returns
  /// the row for a template identifier already recorded. The system's replayed
  /// `createItem` therefore finds the identifier it minted before the crash
  /// (ADR-0003).
  public func beginCreation(
    template: String,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind
  ) async throws -> PendingUpload {
    guard mega != nil, record != nil else { throw UploadFailure.notSignedIn }
    return try await uploads.beginCreation(
      template: template,
      parent: parent,
      name: name,
      kind: kind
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

  // swiftlint:disable function_parameter_count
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
    options: UploadOptions = UploadOptions()
  ) async throws -> StoredItem {
    guard let mega, record != nil else { throw UploadFailure.notSignedIn }
    let requestedDestination = destination ?? .parent(parent)
    if options.renames, template == nil, kind == .file, stagedPath != nil {
      // A rename onto a taken name is refused here, before the exposure rename
      // below changes MEGA's file (CONF-15).
      try await uploads.refuseClashBeforeExposureRename(
        item: item, name: name, destination: requestedDestination, moves: options.moves,
        mega: mega)
    }
    // A save whose name the SDK's lookup would hit on another file renames its
    // file first, so the upload can only find the file itself (CONF-15).
    let renamed = try await uploads.renameExposedSave(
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
  // swiftlint:enable function_parameter_count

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

  public func sweepStrayUploads() async {
    guard let mega else { return }
    await uploads.sweepStrays(mega: mega)
  }

  /// Stops the SDK clients and commits their transfer caches before the app
  /// exits, so an unfinished upload resumes on the next start.
  public func shutdown() async {
    await uploads.stopObserving()
    // The SDK is going away, so no `NULL` will end a reload still awaited.
    failReloadWaiters(ReloadError.shutDown)
    mega?.shutdown()
  }
}
