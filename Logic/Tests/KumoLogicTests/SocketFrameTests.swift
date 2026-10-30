import Foundation
import Testing

@testable import KumoLogic

struct SocketFrameTests {
  private let id = UUID()

  @Test func frameRoundTripsOneMessage() throws {
    let message = SocketMessage.answer(.appDescription(id: id, text: "Kumo answered"))
    var buffer = try SocketFrame<SocketMessage>.encode(message)

    #expect(buffer.count > 4)
    #expect(try SocketFrame<SocketMessage>.decode(from: &buffer) == message)
    #expect(buffer.isEmpty)
  }

  @Test func incompleteFrameWaits() throws {
    var buffer = try SocketFrame<SocketMessage>.encode(.request(.appDescription(id: id)))
    buffer.removeLast()

    #expect(try SocketFrame<SocketMessage>.decode(from: &buffer) == nil)
    #expect(!buffer.isEmpty)
  }

  @Test func partialHeaderWaits() throws {
    var buffer = Data([0, 0, 0])

    #expect(try SocketFrame<SocketMessage>.decode(from: &buffer) == nil)
  }

  @Test func oversizedFrameThrows() throws {
    var buffer = Data([0xFF, 0xFF, 0xFF, 0xFF])

    #expect(throws: SocketFrameError.self) {
      try SocketFrame<SocketMessage>.decode(from: &buffer)
    }
  }

  @Test func malformedBodyThrows() throws {
    var buffer = Data([0, 0, 0, 2, 0x7B, 0x7D])

    #expect(throws: SocketFrameError.self) {
      try SocketFrame<SocketMessage>.decode(from: &buffer)
    }
  }
}
