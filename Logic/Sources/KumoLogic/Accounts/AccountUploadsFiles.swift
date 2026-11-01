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
      if pending == nil, row == nil {
        try? manager.removeItem(at: file)
      }
    }
  }

  func validateParent(_ parent: ItemIdentifier?, reader: ItemStoreReader) throws {
    guard let parent else { return }
    guard let row = try reader.item(parent) else { throw UploadFailure.itemMissing }
    guard row.kind == .folder else { throw UploadFailure.notAFolder }
  }

  func sourceStamp(for url: URL) throws -> SourceStamp {
    guard
      let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
      let size = (attributes[.size] as? NSNumber)?.int64Value
    else {
      throw UploadFailure.invalidStagingPath
    }
    return SourceStamp(
      size: size,
      modified: attributes[.modificationDate] as? Date,
      inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
    )
  }
}
