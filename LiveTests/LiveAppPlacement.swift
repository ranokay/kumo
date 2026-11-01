import Foundation
import KumoLogic

extension LiveApp {
  /// Writes a source file into the app group, where the app can read it.
  func placeSource(_ contents: Data, name: String) throws -> URL {
    let directory = containerURL.appendingPathComponent("LiveSources", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    try contents.write(to: url)
    return url
  }

  /// Writes a large source file into the app group without holding it in
  /// memory. Every chunk carries the file's own tag, so MEGA cannot answer the
  /// upload from its deduplicated copies and a scenario that watches an upload
  /// run has a real transfer in front of it.
  func placeLargeSource(named name: String, megabytes: Int) throws -> URL {
    let directory = containerURL.appendingPathComponent("LiveSources", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
      throw LiveFailure.unexpected("could not create \(url.path)")
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    let tag = Data("\(url.lastPathComponent)".utf8)
    var block = Data(repeating: 0x5A, count: 1 << 20)
    block.replaceSubrange(0..<min(tag.count, 64), with: tag.prefix(64))
    for index in 0..<megabytes {
      block[64] = UInt8(truncatingIfNeeded: index)
      try handle.write(contentsOf: block)
    }
    return url
  }

  /// Creates a file or folder in the Drive's Finder folder through the app,
  /// which holds the security-scoped URL the sandboxed runner cannot claim.
  func placeItem(account: String, path: String, source: URL?, kind: String) throws {
    let answer = try sendDebug(
      .placeItem(id: UUID(), account: account, path: path, source: source?.path, kind: kind),
      timeout: 300
    )
    guard case .itemPlaced = answer else {
      throw LiveFailure.unexpected("unexpected place-item answer \(answer)")
    }
    print("live placed \(kind) at \(path)")
  }

  /// Remove Download by identifier, for an item whose call is still open and
  /// whose row does not exist yet.
  func evict(identifier: String, account: String) throws {
    let answer = try sendDebug(
      .evictIdentifier(id: UUID(), account: account, identifier: identifier),
      timeout: 60
    )
    guard case .evicted = answer else {
      throw LiveFailure.unexpected("unexpected evict answer \(answer)")
    }
    print("live evicted \(identifier)")
  }

  /// Drives one Finder file operation on the Drive: rename, move, trash,
  /// remove (rm or Delete Immediately), trashRemove (delete from the Trash) or
  /// restore (Put Back).
  func changeItem(
    account: String,
    operation: String,
    path: String,
    destination: String? = nil
  ) throws {
    let answer = try sendDebug(
      .changeItem(
        id: UUID(),
        account: account,
        operation: operation,
        path: path,
        destination: destination
      ),
      timeout: 300
    )
    guard case .itemChanged = answer else {
      throw LiveFailure.unexpected("unexpected change answer \(answer)")
    }
    print("live \(operation): \(path) -> \(destination ?? "-")")
  }

  /// Arms the next rename or move of an item to apply another name or parent
  /// on MEGA and return it (UPLOAD-1, UPLOAD-2).
  func armEdit(
    account: String,
    path: String,
    name: String? = nil,
    parentPath: String? = nil
  ) throws {
    let answer = try sendDebug(
      .armEdit(
        id: UUID(),
        account: account,
        path: path,
        name: name,
        parentPath: parentPath
      ),
      timeout: 60
    )
    guard case .editArmed = answer else {
      throw LiveFailure.unexpected("unexpected arm answer \(answer)")
    }
    print("live armed \(path) to \(name ?? "-") in \(parentPath ?? "-")")
  }

  /// The row for an identifier, for an item whose path in the Drive no longer
  /// exists because it is in the Trash.
  func readRow(account: String, identifier: String) throws -> DebugRow {
    let answer = try sendDebug(
      .readRow(id: UUID(), account: account, path: identifier),
      timeout: 30
    )
    switch answer {
    case .row(_, let row):
      return row
    case .failure(_, let reason):
      throw LiveFailure.unexpected("read row failed: \(reason)")
    default:
      throw LiveFailure.unexpected("unexpected row answer \(answer)")
    }
  }
}
