import Darwin
import Foundation

public enum UnixSocketError: Error, Equatable {
  case invalidPath
  case createFailed(Int32)
  case connectFailed(Int32)
  case bindFailed(Int32)
  case listenFailed(Int32)
  case writeFailed(Int32)
  case readFailed(Int32)
  case timedOut
  case closed
  case unexpectedMessage
}

/// The client side of the app-group socket. One request per connection; the
/// server sends zero or more progress messages and then one answer.
public struct UnixSocketClient: Sendable {
  public let path: String
  public let timeout: TimeInterval

  public init(path: URL, timeout: TimeInterval = 2) {
    self.path = path.path
    self.timeout = timeout
  }

  public func exchange(
    _ request: SocketRequest,
    connected: () -> Void = {},
    sent: () -> Void = {},
    progress: (SocketProgress) -> Void = { _ in }
  ) throws -> SocketAnswer {
    let descriptor = try openConnection()
    defer { close(descriptor) }
    connected()

    try writeAll(try SocketFrame.encode(.request(request)), to: descriptor)
    sent()

    var buffer = Data()
    while true {
      if let message = try SocketFrame.decode(from: &buffer) {
        switch message {
        case .progress(let value):
          progress(value)
        case .answer(let value):
          return value
        case .request:
          throw UnixSocketError.unexpectedMessage
        }
      } else {
        buffer.append(try readChunk(descriptor))
      }
    }
  }

  private func openConnection() throws -> Int32 {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw UnixSocketError.createFailed(errno) }
    do {
      try setTimeouts(descriptor, seconds: timeout)
      try connectSocket(descriptor, path: path)
    } catch {
      close(descriptor)
      throw error
    }
    return descriptor
  }
}

/// The app side of the app-group socket. The handler runs on a private queue,
/// one request at a time; its replies are written in order.
public final class UnixSocketServer: @unchecked Sendable {
  public typealias Handler = @Sendable (SocketRequest) -> [SocketMessage]
  public typealias SentHandler = @Sendable (SocketMessage) -> Void

  private let path: String
  private let timeout: TimeInterval
  private let handler: Handler
  private let sent: SentHandler
  private let queue = DispatchQueue(label: "dev.ranokay.kumo.socket-server")
  private let lock = NSLock()
  private let descriptor: Int32
  private var started = false
  private var stopped = false

  public init(
    path: URL,
    timeout: TimeInterval = 2,
    handler: @escaping Handler,
    sent: @escaping SentHandler = { _ in }
  ) throws {
    self.path = path.path
    self.timeout = timeout
    self.handler = handler
    self.sent = sent

    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw UnixSocketError.createFailed(errno) }
    self.descriptor = descriptor

    do {
      unlink(path.path)
      try bindSocket(descriptor, path: path.path)
      guard listen(descriptor, 8) == 0 else { throw UnixSocketError.listenFailed(errno) }
    } catch {
      close(descriptor)
      unlink(path.path)
      throw error
    }
  }

  public func start() {
    lock.lock()
    guard !started, !stopped else {
      lock.unlock()
      return
    }
    started = true
    lock.unlock()
    queue.async { [self] in run() }
  }

  /// Ends the accept loop. The loop closes the descriptor and unlinks the
  /// socket file on its way out.
  public func stop() {
    lock.lock()
    guard !stopped else {
      lock.unlock()
      return
    }
    stopped = true
    let wasStarted = started
    lock.unlock()

    // A server stopped before it starts has no loop to clean up.
    if !wasStarted {
      close(descriptor)
      unlink(path)
    }
  }

  private var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }

  private func run() {
    // Poll rather than block in accept: shutdown does not wake a listening
    // socket on macOS, so stop() needs a bounded wait to notice.
    var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    while true {
      if isStopped { break }
      let ready = poll(&pollDescriptor, 1, 100)
      if ready < 0 {
        if errno == EINTR { continue }
        break
      }
      if ready == 0 { continue }

      let connection = accept(descriptor, nil, nil)
      if connection < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN || errno == EWOULDBLOCK { continue }
        if isStopped { break }
        // A persistent error such as EMFILE must not spin a core.
        usleep(50_000)
        continue
      }
      handle(connection)
    }
    close(descriptor)
    unlink(path)
  }

  private func handle(_ connection: Int32) {
    defer { close(connection) }
    try? setTimeouts(connection, seconds: timeout)

    var buffer = Data()
    do {
      while true {
        if let message = try SocketFrame.decode(from: &buffer) {
          guard case .request(let request) = message else { return }
          for reply in handler(request) {
            try writeAll(try SocketFrame.encode(reply), to: connection)
            sent(reply)
          }
          return
        }
        buffer.append(try readChunk(connection))
      }
    } catch {
      return
    }
  }
}

private func setTimeouts(_ descriptor: Int32, seconds: TimeInterval) throws {
  var value = timeval(
    tv_sec: Int(seconds),
    tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000)
  )
  let size = socklen_t(MemoryLayout<timeval>.size)
  guard
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &value, size) == 0,
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &value, size) == 0
  else {
    throw UnixSocketError.createFailed(errno)
  }
}

private func makeAddress(_ path: String) throws -> sockaddr_un {
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let bytes = Array(path.utf8)
  let capacity = MemoryLayout.size(ofValue: address.sun_path)
  guard bytes.count < capacity else { throw UnixSocketError.invalidPath }
  withUnsafeMutablePointer(to: &address.sun_path) { pointer in
    pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { characters in
      for (index, byte) in bytes.enumerated() {
        characters[index] = CChar(bitPattern: byte)
      }
      characters[bytes.count] = 0
    }
  }
  return address
}

private func bindSocket(_ descriptor: Int32, path: String) throws {
  var address = try makeAddress(path)
  let size = socklen_t(MemoryLayout<sockaddr_un>.size)
  let result = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      bind(descriptor, $0, size)
    }
  }
  guard result == 0 else { throw UnixSocketError.bindFailed(errno) }
}

private func connectSocket(_ descriptor: Int32, path: String) throws {
  var address = try makeAddress(path)
  let size = socklen_t(MemoryLayout<sockaddr_un>.size)
  let result = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(descriptor, $0, size)
    }
  }
  guard result == 0 else { throw UnixSocketError.connectFailed(errno) }
}

private func writeAll(_ data: Data, to descriptor: Int32) throws {
  try data.withUnsafeBytes { raw in
    guard let base = raw.baseAddress else { return }
    var offset = 0
    while offset < raw.count {
      let written = write(descriptor, base.advanced(by: offset), raw.count - offset)
      if written > 0 {
        offset += written
        continue
      }
      if written < 0, errno == EINTR { continue }
      if written < 0, errno == EAGAIN || errno == EWOULDBLOCK {
        throw UnixSocketError.timedOut
      }
      throw UnixSocketError.writeFailed(errno)
    }
  }
}

private func readChunk(_ descriptor: Int32) throws -> Data {
  var buffer = [UInt8](repeating: 0, count: 4096)
  while true {
    let count = read(descriptor, &buffer, buffer.count)
    if count > 0 { return Data(buffer.prefix(count)) }
    if count == 0 { throw UnixSocketError.closed }
    if errno == EINTR { continue }
    if errno == EAGAIN || errno == EWOULDBLOCK {
      throw UnixSocketError.timedOut
    }
    throw UnixSocketError.readFailed(errno)
  }
}
