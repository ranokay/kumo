import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0018's window: a read-ahead fetches 16 MiB ahead, and a later call that
/// extends a finished window starts its pump again.
@Suite("Account streaming windows", .serialized)
struct AccountStreamingWindowTests {
  private static let alignment: Int64 = 16 << 10

  private func signIn(_ harness: Harness, path: [String]) async throws -> StoredItem {
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    return try #require(try await harness.engine.readRow(at: path.joined(separator: "/")))
  }

  @Test("STREAM-2: a call past a finished window restarts its pump")
  func aCallPastAFinishedWindowRestartsItsPump() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let streams = harness.server.streams
    streams.setChunkBytes(100_000)

    // The first call fetches 16 MiB past its start; the pump then returns.
    _ = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 0,
      length: 16 << 10,
      alignment: Self.alignment
    )
    let window = (16 << 20) + (16 << 10)
    #expect(
      await waitUntil {
        (await harness.engine.streaming.fetchedThrough(
          for: row.identifier, handle: row.handle, from: 0) ?? 0) == window
      },
      "the read-ahead did not fetch its first window")

    // A call inside the finished window extends it. The pump must start again.
    _ = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 16 << 20,
      length: 64 << 10,
      alignment: Self.alignment
    )
    #expect(
      await waitUntil {
        (await harness.engine.streaming.fetchedThrough(
          for: row.identifier, handle: row.handle, from: 0) ?? 0) >= 18 << 20
      },
      "a call inside the window did not restart the pump past its old end")

    // A call that starts past the old end is answered by the restarted pump.
    let answer = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 17 << 20,
      length: 64 << 10,
      alignment: Self.alignment
    )
    #expect(answer.offset == 17 << 20)
    #expect(
      StreamFixture.bytes(inFileAt: answer.path, at: answer.offset, length: answer.length)
        == StreamFixture.bytes(at: answer.offset, length: answer.length),
      "the restarted pump served other bytes")
  }
}
