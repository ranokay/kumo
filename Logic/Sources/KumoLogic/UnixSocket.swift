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
  case optionFailed(Int32)
  case timedOut
  case closed
  case unexpectedMessage
}

/// The client side of a Unix-domain socket. One request per connection; the
/// server sends zero or more messages and then one answer. The `isAnswer`
/// closure tells the client which message ends the exchange.
public struct UnixSocketClient<Message: Codable & Sendable>: Sendable {
  public let path: String
  public let timeout: TimeInterval

  public init(path: URL, timeout: TimeInterval = 2) {
    self.path = path.path
    self.timeout = timeout
  }

  public func exchange(
    _ request: Message,
    connected: () -> Void = {},
    sent: () -> Void = {},
    progress: (Message) -> Void = { _ in },
    isAnswer: (Message) -> Bool
  ) throws -> Message {
    let descriptor = try openConnection()
    defer { close(descriptor) }
    connected()

    try writeAll(try SocketFrame.encode(request), to: descriptor)
    sent()

    var buffer = Data()
    while true {
      if let message = try SocketFrame<Message>.decode(from: &buffer) {
        if isAnswer(message) {
          return message
        }
        progress(message)
      } else {
        buffer.append(try readChunk(descriptor))
      }
    }
  }

  private func openConnection() throws -> Int32 {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw UnixSocketError.createFailed(errno) }
    do {
      try setNoSigPipe(descriptor)
      try setTimeouts(descriptor, read: timeout, write: timeout)
      try connectSocket(descriptor, path: path)
    } catch {
      close(descriptor)
      throw error
    }
    return descriptor
  }
}

/// The extension's app-group protocol: a typed request, progress messages and
/// an answer.
extension UnixSocketClient where Message == SocketMessage {
  public func exchange(
    _ request: SocketRequest,
    connected: () -> Void = {},
    sent: () -> Void = {},
    progress: (SocketProgress) -> Void = { _ in }
  ) throws -> SocketAnswer {
    let reply = try exchange(
      .request(request),
      connected: connected,
      sent: sent,
      progress: { message in
        if case .progress(let value) = message {
          progress(value)
        }
      },
      isAnswer: { message in
        if case .answer = message { true } else { false }
      }
    )
    guard case .answer(let answer) = reply else {
      throw UnixSocketError.unexpectedMessage
    }
    return answer
  }
}

/// The app side of a Unix-domain socket. The handler runs on a private queue,
/// one request at a time; its replies are written in order.
public final class UnixSocketServer<Message: Codable & Sendable>: @unchecked Sendable {
  public typealias Handler = @Sendable (Message) -> [Message]
  public typealias SentHandler = @Sendable (Message) -> Void

  private let path: String
  private let timeout: TimeInterval
  private let handler: Handler
  private let sent: SentHandler
  private let queue = DispatchQueue(label: "dev.ranokay.kumo.socket-server")
  private let lock = NSLock()
  private let descriptor: Int32
  private let wakeRead: Int32
  private let wakeWrite: Int32
  private var started = false
  private var stopped = false
  private var closed = false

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

    var wakeDescriptors: [Int32] = [0, 0]
    guard pipe(&wakeDescriptors) == 0 else {
      close(descriptor)
      throw UnixSocketError.createFailed(errno)
    }
    self.wakeRead = wakeDescriptors[0]
    self.wakeWrite = wakeDescriptors[1]

    do {
      unlink(path.path)
      try bindSocket(descriptor, path: path.path)
      guard listen(descriptor, 8) == 0 else { throw UnixSocketError.listenFailed(errno) }
    } catch {
      // The instance is fully initialized, so deinit runs on this throw.
      // Mark the descriptors closed here so it does not close them again.
      lock.lock()
      closeAllLocked()
      lock.unlock()
      throw error
    }
  }

  deinit {
    lock.lock()
    closeAllLocked()
    lock.unlock()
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

  /// Ends the accept loop. The loop closes the descriptors and unlinks the
  /// socket file on its way out.
  public func stop() {
    lock.lock()
    defer { lock.unlock() }
    guard !stopped else { return }
    stopped = true

    if started {
      // Wake the blocked poll.
      var byte: UInt8 = 1
      _ = write(wakeWrite, &byte, 1)
    } else {
      closeAllLocked()
    }
  }

  private var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }

  private func closeAllLocked() {
    guard !closed else { return }
    closed = true
    close(descriptor)
    unlink(path)
    close(wakeRead)
    close(wakeWrite)
  }

  private func run() {
    // Block in poll until a client connects or stop() writes the wake pipe,
    // so an idle server costs no wakeups.
    var descriptors = [
      pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0),
      pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
    ]
    while true {
      if isStopped { break }
      let ready = poll(&descriptors, nfds_t(descriptors.count), -1)
      if ready < 0 {
        if errno == EINTR { continue }
        break
      }
      if descriptors[1].revents & Int16(POLLIN) != 0 { break }
      if descriptors[0].revents & Int16(POLLIN) == 0 { continue }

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

    lock.lock()
    closeAllLocked()
    lock.unlock()
  }

  private func handle(_ connection: Int32) {
    defer { close(connection) }
    // A peer that disconnects during the reply must fail the write, not the
    // process.
    guard (try? setNoSigPipe(connection)) != nil else { return }
    guard
      (try? setTimeouts(connection, read: Self.readPollInterval, write: timeout)) != nil
    else { return }

    // Bound the whole request, not each read: a client sending one byte at a
    // time must not hold the accept loop or stop() forever.
    let deadline =
      DispatchTime.now().uptimeNanoseconds &+ UInt64(max(timeout, 0) * 1_000_000_000)
    var buffer = Data()
    do {
      while true {
        if let message = try SocketFrame<Message>.decode(from: &buffer) {
          for reply in handler(message) {
            try writeAll(try SocketFrame.encode(reply), to: connection)
            sent(reply)
          }
          return
        }
        if isStopped || DispatchTime.now().uptimeNanoseconds >= deadline { return }
        do {
          buffer.append(try readChunk(connection))
        } catch UnixSocketError.timedOut {
          continue
        }
      }
    } catch {
      return
    }
  }

  private static var readPollInterval: TimeInterval { 0.1 }
}

private func setNoSigPipe(_ descriptor: Int32) throws {
  var one: Int32 = 1
  guard
    setsockopt(
      descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)
    ) == 0
  else {
    throw UnixSocketError.optionFailed(errno)
  }
}

private func setTimeouts(_ descriptor: Int32, read: TimeInterval, write: TimeInterval) throws {
  var readTimeout = makeTimeval(read)
  var writeTimeout = makeTimeval(write)
  let size = socklen_t(MemoryLayout<timeval>.size)
  guard
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &readTimeout, size) == 0,
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &writeTimeout, size) == 0
  else {
    throw UnixSocketError.optionFailed(errno)
  }
}

private func makeTimeval(_ seconds: TimeInterval) -> timeval {
  timeval(
    tv_sec: Int(seconds),
    tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000)
  )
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
