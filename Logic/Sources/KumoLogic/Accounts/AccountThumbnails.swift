import Foundation

/// One item's image in a thumbnail call.
public struct ThumbnailImage: Sendable, Equatable {
  public let item: ItemIdentifier
  /// Which of MEGA's images the data is, or nil when there is none or the
  /// fetch failed.
  public let kind: MegaImageKind?
  /// MEGA's bytes as stored, padding included, or nil when MEGA holds no image
  /// for the item's content version. That answer is final (ADR-0017).
  public let data: Data?
  /// Why this item's fetch failed. It affects that item alone; the call's other
  /// images still arrive.
  public let failure: String?

  public init(item: ItemIdentifier, kind: MegaImageKind?, data: Data?, failure: String?) {
    self.item = item
    self.kind = kind
    self.data = data
    self.failure = failure
  }
}

/// The image and the kind it came from.
private struct FetchedImage {
  let kind: MegaImageKind
  let data: Data
}

enum ThumbnailFailure: Error, Equatable, CustomStringConvertible {
  case cancelled
  /// The call named an item the store no longer has.
  case itemMissing
  /// The call named a folder.
  case notAFile

  public var description: String {
    switch self {
    case .cancelled: return "cancelled"
    case .itemMissing: return "the item is not in the store"
    case .notAFile: return "the item is not a file"
    }
  }
}

/// Runs one thumbnail call's image fetches. The system asks for a call's images
/// together and MEGA answers one request per storage cluster, so every item
/// starts at once. Nothing here registers as pending work or writes a transfer
/// row: thumbnails aren't transfers, so Pause never holds one (ADR-0013,
/// ADR-0017).
///
/// A request keeps no cache. Each image is written to a file in the temporary
/// folder, read back and deleted, because the SDK fetches to a path.
public actor AccountThumbnails {
  private var calls: [UUID: Task<[ThumbnailImage], Never>] = [:]
  /// A cancel that arrived before its call did. The call consumes it and ends
  /// cancelled, as a cancel that wins the race with the fetch does.
  private var cancelledCalls: Set<UUID> = []

  public init() {}

  /// Fetches each row's image, preview first and the thumbnail only when MEGA
  /// has no preview (ADR-0017). The answers keep the call's order.
  func images(
    for rows: [StoredItem],
    call: UUID,
    mega: any MegaProtocol
  ) async throws -> [ThumbnailImage] {
    if consumeCancelled(call: call) {
      throw ThumbnailFailure.cancelled
    }
    let task = Task.detached(priority: .userInitiated) {
      await Self.fetchAll(rows, mega: mega)
    }
    calls[call] = task
    let images = await task.value
    calls[call] = nil
    if task.isCancelled {
      throw ThumbnailFailure.cancelled
    }
    return images
  }

  /// Ends the call and drops its fetches: each image request still running for
  /// the call is cancelled in MEGA through `cancelImage`, and the call answers
  /// cancelled without waiting for the images to arrive.
  func cancel(call: UUID) {
    if let task = calls.removeValue(forKey: call) {
      task.cancel()
      return
    }
    cancelledCalls.insert(call)
  }

  /// Takes the cancel that arrived before its call did. A request still parked
  /// at the engine's gate checks this, so a cancel that won the race with the
  /// fetch ends the call instead of leaving it held.
  func consumeCancelled(call: UUID) -> Bool {
    cancelledCalls.remove(call) != nil
  }

  private nonisolated static func fetchAll(
    _ rows: [StoredItem],
    mega: any MegaProtocol
  ) async -> [ThumbnailImage] {
    await withTaskGroup(of: ThumbnailImage.self) { group in
      for row in rows {
        group.addTask { await fetch(row, mega: mega) }
      }
      var images: [ItemIdentifier: ThumbnailImage] = [:]
      for await image in group {
        images[image.item] = image
      }
      return rows.compactMap { images[$0.identifier] }
    }
  }

  private nonisolated static func fetch(
    _ row: StoredItem,
    mega: any MegaProtocol
  ) async -> ThumbnailImage {
    do {
      let image = try await image(row, mega: mega)
      return ThumbnailImage(
        item: row.identifier,
        kind: image?.kind,
        data: image?.data,
        failure: nil
      )
    } catch {
      return ThumbnailImage(
        item: row.identifier,
        kind: nil,
        data: nil,
        failure: String(describing: error)
      )
    }
  }

  private nonisolated static func image(
    _ row: StoredItem,
    mega: any MegaProtocol
  ) async throws -> FetchedImage? {
    for kind in [MegaImageKind.preview, .thumbnail] {
      do {
        return FetchedImage(kind: kind, data: try await read(kind, of: row.handle, mega: mega))
      } catch MegaError.noImage {
        continue
      }
    }
    return nil
  }

  private nonisolated static func read(
    _ kind: MegaImageKind,
    of handle: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> Data {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-thumbnail-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent(kind.rawValue)
    try await withTaskCancellationHandler {
      try await mega.image(kind, of: handle, to: url)
    } onCancel: {
      Task { await mega.cancelImage(kind, of: handle) }
    }
    return try Data(contentsOf: url)
  }
}
