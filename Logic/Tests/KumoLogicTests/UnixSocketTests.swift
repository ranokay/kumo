import Foundation
import Testing

@testable import KumoLogic

struct UnixSocketTests {
  private let id = UUID()

  @Test func exchangeDeliversProgressThenAnswer() throws {
    let path = temporarySocketPath()
    let server = try UnixSocketServer(path: path) { request in
      guard case .appDescription(let id) = request else {
        return [.answer(.failure(id: UUID(), reason: "unexpected request"))]
      }
      return [.progress(.started(id: id)), .answer(.appDescription(id: id, text: "Kumo answered"))]
    }
    try server.start()
    defer { server.stop() }

    var progress: [SocketProgress] = []
    let answer = try UnixSocketClient(path: path).exchange(.appDescription(id: id)) {
      progress.append($0)
    }

    #expect(progress == [.started(id: id)])
    #expect(answer == .appDescription(id: id, text: "Kumo answered"))
  }

  @Test func exchangeFailsWhenNothingListens() {
    let path = temporarySocketPath()
    let client = UnixSocketClient(path: path)

    #expect(throws: UnixSocketError.self) {
      try client.exchange(.appDescription(id: id))
    }
  }

  @Test func exchangeFailsWhenTheServerAnswersNothing() throws {
    let path = temporarySocketPath()
    let server = try UnixSocketServer(path: path) { _ in [] }
    try server.start()
    defer { server.stop() }

    #expect(throws: UnixSocketError.self) {
      try UnixSocketClient(path: path, timeout: 0.2).exchange(.appDescription(id: id))
    }
  }

  private func temporarySocketPath() -> URL {
    // AF_UNIX paths are limited to 104 bytes, so keep the file name short.
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "k-\(UUID().uuidString.prefix(8)).sock")
  }
}
