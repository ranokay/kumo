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
    public let progress: @Sendable (MegaTransferProgress) -> Void

    public init(
      call: UUID = UUID(),
      progress: @escaping @Sendable (MegaTransferProgress) -> Void = { _ in
        // The caller does not need this upload's byte counts.
      }
    ) {
      self.call = call
      self.progress = progress
    }
  }

  /// Uploads one item through this Account's MEGA client. The answer carries
  /// the committed row, whose handle is the new content version (ADR-0012).
  public func upload(  // swiftlint:disable:this function_parameter_count
    item: ItemIdentifier,
    template: String?,
    parent: ItemIdentifier?,
    name: String,
    targetParent: ItemIdentifier? = nil,
    targetName: String? = nil,
    kind: MegaNodeKind,
    stagedPath: URL?,
    options: UploadOptions = UploadOptions()
  ) async throws -> StoredItem {
    guard let mega, record != nil else { throw UploadFailure.notSignedIn }
    let row = try await uploads.upload(
      AccountUploads.UploadRequest(
        item: item,
        template: template,
        parent: parent,
        name: name,
        targetParent: targetParent,
        targetName: targetName,
        kind: kind,
        stagedPath: stagedPath,
        call: options.call
      ),
      mega: mega,
      progress: options.progress
    )
    // A retry can carry a rename or a move the running upload did not know
    // about. Apply it once the content is on MEGA.
    guard row.name != name || row.parent != parent else { return row }
    return try await edits.change(
      item: row.identifier,
      name: name,
      destination: .parent(parent),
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

  public func sweepStrayUploads() async {
    guard let mega else { return }
    await uploads.sweepStrays(mega: mega)
  }

  /// Stops the SDK clients and commits their transfer caches before the app
  /// exits, so an unfinished upload resumes on the next start.
  public func shutdown() async {
    await uploads.stopObserving()
    mega?.shutdown()
  }
}
