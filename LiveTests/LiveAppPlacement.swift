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
  /// memory.
  func placeLargeSource(named name: String, megabytes: Int) throws -> URL {
    let directory = containerURL.appendingPathComponent("LiveSources", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
      throw LiveFailure.unexpected("could not create \(url.path)")
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    let block = Data(repeating: 0x5A, count: 1 << 20)
    for _ in 0..<megabytes {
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
}
