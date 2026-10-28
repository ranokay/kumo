import Foundation
import Testing

@testable import KumoLogic

struct SocketMessageTests {
  private let id: UUID

  init() throws {
    self.id = try #require(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
  }

  @Test func requestRoundTrips() throws {
    let message = SocketMessage.request(.appDescription(id: id))
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func progressRoundTrips() throws {
    let message = SocketMessage.progress(.started(id: id))
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func answeredAnswerRoundTrips() throws {
    let message = SocketMessage.answer(.appDescription(id: id, text: "Kumo answered"))
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func failedAnswerRoundTrips() throws {
    let message = SocketMessage.answer(.failure(id: id, reason: "app quit"))
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func requestDecodesFromPinnedJSON() throws {
    let json = Data(
      #"{"request":{"kind":"appDescription","id":"11111111-2222-3333-4444-555555555555"}}"#.utf8
    )
    #expect(
      try JSONDecoder().decode(SocketMessage.self, from: json) == .request(.appDescription(id: id)))
  }

  @Test func progressDecodesFromPinnedJSON() throws {
    let json = Data(
      #"{"progress":{"kind":"started","id":"11111111-2222-3333-4444-555555555555"}}"#.utf8)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: json) == .progress(.started(id: id)))
  }

  @Test func answerDecodesFromPinnedJSON() throws {
    let json = Data(
      #"{"answer":{"kind":"appDescription","id":"11111111-2222-3333-4444-555555555555","text":"Kumo answered"}}"#
        .utf8
    )
    #expect(
      try JSONDecoder().decode(SocketMessage.self, from: json)
        == .answer(.appDescription(id: id, text: "Kumo answered"))
    )
  }

  @Test func failureDecodesFromPinnedJSON() throws {
    let json = Data(
      #"{"answer":{"kind":"failure","id":"11111111-2222-3333-4444-555555555555","reason":"app quit"}}"#
        .utf8
    )
    #expect(
      try JSONDecoder().decode(SocketMessage.self, from: json)
        == .answer(.failure(id: id, reason: "app quit"))
    )
  }
}
