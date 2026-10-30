import Darwin
import Foundation
import Testing

@testable import KumoLogic

struct UnixSocketTests {
  private let id = UUID()

  @Test func exchangeDeliversProgressThenAnswer() throws {
    let path = temporarySocketPath()
    let server = try ExtensionSocketServer(path: path) { message, _ in
      guard case .request(.appDescription(let id)) = message else {
        return [.answer(.failure(id: UUID(), reason: "unexpected request"))]
      }
      return [.progress(.started(id: id)), .answer(.appDescription(id: id, text: "Kumo answered"))]
    }
    server.start()
    defer { server.stop() }

    var events: [String] = []
    var progress: [SocketProgress] = []
    let answer = try ExtensionSocketClient(path: path).exchange(
      .appDescription(id: id),
      connected: { events.append("connected") },
      sent: { events.append("sent") },
      progress: { progress.append($0) }
    )

    #expect(events == ["connected", "sent"])
    #expect(progress == [.started(id: id)])
    #expect(answer == .appDescription(id: id, text: "Kumo answered"))
  }

  @Test func exchangeFailsWhenNothingListens() {
    let path = temporarySocketPath()
    let client = ExtensionSocketClient(path: path)

    #expect(throws: UnixSocketError.self) {
      try client.exchange(.appDescription(id: id))
    }
  }

  @Test func exchangeFailsWhenTheServerAnswersNothing() throws {
    let path = temporarySocketPath()
    let server = try ExtensionSocketServer(path: path) { _, _ in [] }
    server.start()
    defer { server.stop() }

    #expect(throws: UnixSocketError.self) {
      try ExtensionSocketClient(path: path, timeout: 0.2).exchange(.appDescription(id: id))
    }
  }

  @Test func stopRemovesTheSocketFileAndRefusesClients() throws {
    let path = temporarySocketPath()
    let server = try ExtensionSocketServer(path: path) { _, _ in [] }
    server.start()
    #expect(FileManager.default.fileExists(atPath: path.path))

    server.stop()
    let deadline = Date().addingTimeInterval(3)
    while FileManager.default.fileExists(atPath: path.path), Date() < deadline {
      usleep(10_000)
    }

    #expect(!FileManager.default.fileExists(atPath: path.path))
    #expect(throws: UnixSocketError.self) {
      try ExtensionSocketClient(path: path, timeout: 0.2).exchange(.appDescription(id: id))
    }
  }

  @Test func aDisconnectedPeerDoesNotKillTheServer() throws {
    let path = temporarySocketPath()
    let payload = String(repeating: "x", count: 1 << 18)
    let server = try ExtensionSocketServer(path: path) { _, _ in
      [.answer(.appDescription(id: UUID(), text: payload))]
    }
    server.start()
    defer { server.stop() }

    // Send one request, then close before reading the answer. Without
    // SO_NOSIGPIPE this write would terminate the test process.
    try sendAndClose(path: path, request: .appDescription(id: id))
    usleep(200_000)

    let answer = try ExtensionSocketClient(path: path).exchange(.appDescription(id: id))
    guard case .appDescription(_, let text) = answer else {
      Issue.record("expected an app description answer, got \(answer)")
      return
    }
    #expect(text == payload)
  }

  @Test func aSlowClientCannotHoldTheServerOpen() throws {
    let path = temporarySocketPath()
    let server = try ExtensionSocketServer(path: path, timeout: 0.5) { _, _ in
      [.answer(.appDescription(id: UUID(), text: "ok"))]
    }
    server.start()
    defer { server.stop() }

    // Send only part of a frame and keep the connection open. The request
    // deadline, not the per-read timeout, must free the server.
    let slow = try rawConnection(path: path)
    defer { close(slow) }
    let frame = try SocketFrame<SocketMessage>.encode(.request(.appDescription(id: id)))
    _ = frame.prefix(3).withUnsafeBytes { write(slow, $0.baseAddress, 3) }
    usleep(800_000)

    let answer = try ExtensionSocketClient(path: path, timeout: 1).exchange(.appDescription(id: id))
    guard case .appDescription(_, let text) = answer else {
      Issue.record("expected an app description answer, got \(answer)")
      return
    }
    #expect(text == "ok")
  }

  @Test func stopEndsTheServerWithASlowClientConnected() throws {
    let path = temporarySocketPath()
    let server = try ExtensionSocketServer(path: path, timeout: 5) { _, _ in [] }
    server.start()

    let slow = try rawConnection(path: path)
    defer { close(slow) }
    let frame = try SocketFrame<SocketMessage>.encode(.request(.appDescription(id: id)))
    _ = frame.prefix(3).withUnsafeBytes { write(slow, $0.baseAddress, 3) }
    usleep(200_000)

    server.stop()
    let deadline = Date().addingTimeInterval(2)
    while FileManager.default.fileExists(atPath: path.path), Date() < deadline {
      usleep(10_000)
    }
    #expect(!FileManager.default.fileExists(atPath: path.path))
  }

  private func sendAndClose(path: URL, request: SocketRequest) throws {
    let descriptor = try rawConnection(path: path)
    defer { close(descriptor) }

    let frame = try SocketFrame<SocketMessage>.encode(.request(request))
    let written = frame.withUnsafeBytes { raw in
      write(descriptor, raw.baseAddress, frame.count)
    }
    try #require(written == frame.count)
  }

  private func rawConnection(path: URL) throws -> Int32 {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(descriptor >= 0)

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.path.utf8)
    try #require(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
    withUnsafeMutablePointer(to: &address.sun_path) { pointer in
      pointer.withMemoryRebound(to: CChar.self, capacity: bytes.count + 1) { characters in
        for (index, byte) in bytes.enumerated() {
          characters[index] = CChar(bitPattern: byte)
        }
        characters[bytes.count] = 0
      }
    }
    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
    let result = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, size)
      }
    }
    if result != 0 {
      close(descriptor)
      try #require(result == 0)
    }
    return descriptor
  }

  private func temporarySocketPath() -> URL {
    // AF_UNIX paths are limited to 104 bytes, so keep the file name short.
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "k-\(UUID().uuidString.prefix(8)).sock")
  }
}
