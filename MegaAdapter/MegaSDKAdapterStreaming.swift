import Foundation
import KumoLogic

extension MegaSDKAdapter {
  /// Streams the range with the SDK's `startStreaming`. The SDK calls the data
  /// block on its own thread and waits for it, so Kumo writes the bytes into
  /// its cache there and returns false once the read is no longer wanted
  /// (`docs/research/mega-streaming.md`).
  public func startStreaming(
    _ handle: MegaHandle,
    from offset: Int64,
    length: Int64,
    as token: MegaStreamToken,
    data: @escaping @Sendable (MegaStreamChunk) -> Bool
  ) async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      client.startStreaming(
        ofNode: handle.rawValue,
        offset: offset,
        length: length,
        identifier: token.rawValue.uuidString,
        data: { position, bytes in
          data(MegaStreamChunk(offset: position, data: bytes as Data))
        },
        completion: { failure in
          if let failure {
            continuation.resume(throwing: Self.generalError(failure, node: handle))
          } else {
            continuation.resume()
          }
        }
      )
    }
  }

  // The protocol requires an async call; the SDK cancel is synchronous.
  // swiftlint:disable:next async_without_await
  public func cancelStreaming(_ handle: MegaHandle, as token: MegaStreamToken) async {
    client.cancelStreaming(withIdentifier: token.rawValue.uuidString)
  }
}
