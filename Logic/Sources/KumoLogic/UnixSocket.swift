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

/// The app side of a Unix-domain socket. The handler runs on its own queue per
/// connection, so a slow request doesn't stop another client from connecting,
/// and may send progress messages while it works. Its returned messages follow
/// the sent ones.
public final class UnixSocketServer<Message: Codable & Sendable>: @unchecked Sendable {
  /// One request; `send` writes a message before the handler returns, and the
  /// returned messages end the exchange.
  public typealias Handler = @Sendable (Message, @escaping @Sendable (Message) -> Void) -> [Message]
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

  private var activeConnections: Set<Int32> = []

  private func closeAllLocked() {
    guard !closed else { return }
    closed = true
    for connection in activeConnections {
      shutdown(connection, Int32(SHUT_RDWR))
    }
    activeConnections.removeAll()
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
      // A client must be answered within its timeout even while the process's
      // libdispatch pool is busy. A dedicated thread per connection is not
      // queued behind other work, as `DispatchQueue.async` can be: a parallel
      // test run delayed these handlers by up to 1.95 s. This is required for
      // #66's live merge gate, which this flake blocked.
      let thread = Thread { [self] in
        autoreleasepool {
          handle(connection)
        }
      }
      thread.start()
    }

    lock.lock()
    closeAllLocked()
    lock.unlock()
  }

  private func handle(_ connection: Int32) {
    let peer = Peer(descriptor: connection)
    lock.lock()
    let admitted = !closed
    if admitted {
      activeConnections.insert(connection)
    }
    lock.unlock()
    guard admitted else {
      peer.close()
      return
    }
    defer {
      lock.lock()
      activeConnections.remove(connection)
      lock.unlock()
      peer.close()
    }
    // A peer that disconnects during the reply must fail the write, not the
    // process.
    guard (try? setNoSigPipe(connection)) != nil else { return }
    guard
      (try? setTimeouts(connection, read: Self.readPollInterval, write: timeout)) != nil
    else { return }

    // Bound the whole request, not each read: a client sending one byte at a
    // time must not hold the connection forever.
    let deadline =
      DispatchTime.now().uptimeNanoseconds &+ UInt64(max(timeout, 0) * 1_000_000_000)
    var buffer = Data()
    do {
      while true {
        if let message = try SocketFrame<Message>.decode(from: &buffer) {
          let send: @Sendable (Message) -> Void = { reply in
            peer.send(try? SocketFrame.encode(reply))
          }
          for reply in handler(message, send) {
            peer.send(try? SocketFrame.encode(reply))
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
