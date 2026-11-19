import Foundation

/// Identifies one streamed read, so a cancel stops exactly that read. The SDK
/// knows streams by their transfer tag; Kumo's seam keeps the caller's token
/// instead, because a tag only exists once the SDK thread runs (ADR-0018).
public struct MegaStreamToken: Hashable, Sendable {
  public let rawValue: UUID

  public init(rawValue: UUID = UUID()) {
    self.rawValue = rawValue
  }
}

/// One buffer MEGA delivered for a streamed read. Buffers arrive in file order
/// and their offsets are the file's, not the read's (`docs/research/mega-streaming.md`).
public struct MegaStreamChunk: Sendable, Equatable {
  public let offset: Int64
  public let data: Data

  public init(offset: Int64, data: Data) {
    self.offset = offset
    self.data = data
  }
}
