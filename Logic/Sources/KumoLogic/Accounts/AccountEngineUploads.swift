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
    kind: MegaNodeKind,
    stagedPath: URL?,
    options: UploadOptions = UploadOptions()
  ) async throws -> StoredItem {
    guard let mega, record != nil else { throw UploadFailure.notSignedIn }
    return try await uploads.upload(
      AccountUploads.UploadRequest(
        item: item,
        template: template,
        parent: parent,
        name: name,
        kind: kind,
        stagedPath: stagedPath,
        call: options.call
      ),
      mega: mega,
      progress: options.progress
    )
  }

  /// Applies the changes an upload's claim held, after its row was committed
  /// or its call failed.
  func releaseHeldUploadChanges(_ changes: [MegaNodeChange]) {
    changeApplier?.releaseHeld(changes)
  }
}
