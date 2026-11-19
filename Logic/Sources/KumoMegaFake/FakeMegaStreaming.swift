import Foundation
import KumoLogic

extension FakeMega {
  /// Fetches the range from the fake's bytes in the control's buffer size
  /// (1 MiB by default), in file order.
  /// A range past the file's last byte fails with API_EARGS, as the SDK does
  /// (`src/megaapi_impl.cpp:21305`).
  public func startStreaming(
    _ handle: MegaHandle,
    from offset: Int64,
    length: Int64,
    as token: MegaStreamToken,
    data: @escaping @Sendable (MegaStreamChunk) -> Bool
  ) async throws {
    let email = try fetchedEmail()
    let node = try server.node(handle, email: email)
    guard node.kind == .file else { throw MegaError.nodeNotFound(handle) }
    let size = node.size ?? 0
    guard offset >= 0, length >= 0, offset + length <= size else {
      throw MegaError.mega(code: -4, message: "API_EARGS")
    }
    server.streams.startedRead(handle, token: token)
    defer { server.streams.finishedRead(handle) }
    if server.streams.consumeFailure(handle: handle, offset: offset) {
      throw MegaError.mega(code: -13, message: "Incomplete")
    }

    let chunk = server.streams.chunkBytes
    let pacing = server.streams.chunkPacingMilliseconds
    var delivered: Int64 = 0
    while delivered < length {
      if await server.streams.waitIfHeld(handle, token: token) { throw MegaError.cancelled }
      if Task.isCancelled { throw MegaError.cancelled }
      let step = min(chunk, length - delivered)
      let bytes = try server.streamBytes(
        handle: handle,
        email: email,
        offset: offset + delivered,
        length: step
      )
      guard data(MegaStreamChunk(offset: offset + delivered, data: bytes)) else {
        throw MegaError.cancelled
      }
      delivered += step
      if pacing > 0 {
        try? await Task.sleep(for: .milliseconds(pacing))
      }
      await Task.yield()
    }
  }

  public func cancelStreaming(_ handle: MegaHandle, as token: MegaStreamToken) async {
    await server.streams.cancel(token: token)
  }
}

extension FakeMegaServer {
  /// A streamed read's bytes: the fixture's content, or an offset-derived
  /// pattern for the large samples that carry none, so every offset has a
  /// value a test can predict.
  func streamBytes(
    handle: MegaHandle,
    email: String,
    offset: Int64,
    length: Int64
  ) throws -> Data {
    let stored = content(for: handle, email: email)
    if let stored {
      let start = Int(offset)
      let end = start + Int(length)
      guard start >= 0, end <= stored.count else {
        throw MegaError.mega(code: -4, message: "API_EARGS")
      }
      return stored.subdata(in: start..<end)
    }
    var bytes = Data(count: Int(length))
    bytes.withUnsafeMutableBytes { raw in
      guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
      for index in 0..<Int(length) {
        base[index] = UInt8(truncatingIfNeeded: (offset + Int64(index)) &* 31)
      }
    }
    return bytes
  }
}
