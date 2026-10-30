import Darwin
import Foundation

/// One accepted connection. A handler's progress writes and its final answer
/// share it, and a send that arrives after the exchange closed is dropped
/// rather than writing to a reused descriptor.
final class Peer: @unchecked Sendable {
  private let descriptor: Int32
  private let lock = NSLock()
  private var open = true

  init(descriptor: Int32) {
    self.descriptor = descriptor
  }

  func send(_ frame: Data?) {
    guard let frame else { return }
    lock.lock()
    defer { lock.unlock() }
    guard open else { return }
    _ = try? writeAll(frame, to: descriptor)
  }

  func close() {
    lock.lock()
    defer { lock.unlock() }
    guard open else { return }
    open = false
    Darwin.close(descriptor)
  }
}

func setNoSigPipe(_ descriptor: Int32) throws {
  var one: Int32 = 1
  guard
    setsockopt(
      descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)
    ) == 0
  else {
    throw UnixSocketError.optionFailed(errno)
  }
}

func setTimeouts(_ descriptor: Int32, read: TimeInterval, write: TimeInterval) throws {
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

func makeAddress(_ path: String) throws -> sockaddr_un {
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

func bindSocket(_ descriptor: Int32, path: String) throws {
  var address = try makeAddress(path)
  let size = socklen_t(MemoryLayout<sockaddr_un>.size)
  let result = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      bind(descriptor, $0, size)
    }
  }
  guard result == 0 else { throw UnixSocketError.bindFailed(errno) }
}

func connectSocket(_ descriptor: Int32, path: String) throws {
  var address = try makeAddress(path)
  let size = socklen_t(MemoryLayout<sockaddr_un>.size)
  let result = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(descriptor, $0, size)
    }
  }
  guard result == 0 else { throw UnixSocketError.connectFailed(errno) }
}

func writeAll(_ data: Data, to descriptor: Int32) throws {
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

func readChunk(_ descriptor: Int32) throws -> Data {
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
