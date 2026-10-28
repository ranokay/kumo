import Foundation

/// The app-group container check: files one process writes and the other
/// reads. This proves both sandboxed processes can read and write the group
/// container; it never supplies the socket answer.
public struct ContainerReceipts: Sendable {
  public let directoryURL: URL

  public init(directoryURL: URL) {
    self.directoryURL = directoryURL
  }

  @discardableResult
  public func write(_ text: String, name: String) throws -> URL {
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    let url = directoryURL.appendingPathComponent(name).appendingPathExtension("txt")
    try Data(text.utf8).write(to: url)
    return url
  }

  public func read(name: String) throws -> String {
    let url = directoryURL.appendingPathComponent(name).appendingPathExtension("txt")
    return try String(contentsOf: url, encoding: .utf8)
  }

  public func url(forName name: String) -> URL {
    directoryURL.appendingPathComponent(name).appendingPathExtension("txt")
  }
}
