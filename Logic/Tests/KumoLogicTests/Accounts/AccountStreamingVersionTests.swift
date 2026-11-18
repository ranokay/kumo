import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0018's cache lifetime across a read-ahead's failure, a row that goes
/// missing and a new content version.
@Suite("Account streaming versions", .serialized)
struct AccountStreamingVersionTests {
  private static let alignment: Int64 = 16 << 10

  private func signIn(_ harness: Harness, path: [String]) async throws -> StoredItem {
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    return try #require(try await harness.engine.readRow(at: path.joined(separator: "/")))
  }

  @Test("STREAM-4: one buffered read the SDK ends early is tried again")
  func aDroppedReadIsRetried() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    harness.server.streams.failNextRead(row.handle, at: 0)

    let answer = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 0,
      length: 16 << 10,
      alignment: Self.alignment
    )
    #expect(answer.offset == 0)
    #expect(
      StreamFixture.bytes(inFileAt: answer.path, at: 0, length: answer.length)
        == StreamFixture.bytes(at: 0, length: answer.length)
    )
    #expect(harness.server.streams.startedStreams >= 2, "the dropped read was not tried again")
  }

  @Test("STREAM-4: a new Version fails a call still waiting with the version's reason")
  func aNewVersionFailsAWaitingCall() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let streams = harness.server.streams
    streams.hold(row.handle)
    let call = Task { () -> StreamFailure? in
      do {
        _ = try await harness.engine.partialContents(
          item: row.identifier,
          call: UUID(),
          offset: 0,
          length: 16 << 20,
          alignment: Self.alignment
        )
        return nil
      } catch let failure as StreamFailure {
        return failure
      } catch {
        return nil
      }
    }
    #expect(await streams.waitUntilHeld(row.handle))

    let writer = FakeMega(server: harness.server)
    _ = try await writer.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await writer.fetchNodes { _ in
      // The second writer needs the tree.
    }
    let local = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-stream-version-\(UUID().uuidString).bin")
    try Data(repeating: 0x7F, count: 64).write(to: local)
    defer { try? FileManager.default.removeItem(at: local) }
    _ = try await writer.uploadFile(
      at: local, named: "big.bin", in: StreamFixture.folderHandle)
    try? await writer.logout()

    #expect(await call.value == .versionChanged, "the waiting call did not report the new version")
  }

  @Test("STREAM-4: one reader's failed stream leaves another reader's cache and calls alone")
  func aFailedStreamLeavesAnotherReaderAlone() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let streams = harness.server.streams

    // A first reader fetches and keeps its cache.
    let first = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 20 << 20,
      length: 16 << 10,
      alignment: Self.alignment
    )
    #expect(first.offset == 20 << 20)
    #expect(
      await waitUntil {
        (await harness.engine.streaming.fetchedThrough(
          for: row.identifier, handle: row.handle, from: 20 << 20) ?? 0) > (20 << 20)
      }
    )

    // The second reader's reads fail until its retries run out.
    for _ in 0...AccountStreaming.streamRetries {
      streams.failNextRead(row.handle, at: 0)
    }
    do {
      _ = try await harness.engine.partialContents(
        item: row.identifier,
        call: UUID(),
        offset: 0,
        length: 16 << 10,
        alignment: Self.alignment
      )
      Issue.record("the failed stream answered a range")
    } catch StreamFailure.readFailed {
      // The call retries at the system's level.
    }
    #expect(
      await harness.engine.streaming.fetchedThrough(
        for: row.identifier, handle: row.handle, from: 20 << 20) != nil,
      "one reader's failure deleted another reader's cache"
    )
    let second = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 20 << 20,
      length: 64 << 10,
      alignment: Self.alignment
    )
    #expect(second.offset == 20 << 20)
    #expect(
      StreamFixture.bytes(inFileAt: second.path, at: second.offset, length: second.length)
        == StreamFixture.bytes(at: second.offset, length: second.length)
    )
  }

  @Test("STREAM-4: a row gone for a moment leaves its read-ahead running")
  func aMissingRowLeavesTheReadAheadRunning() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    _ = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 0,
      length: 16 << 10,
      alignment: Self.alignment
    )

    // Another device deletes the node. The store loses the row, but a read
    // that was running must not lose its bytes to the missing row.
    let writer = FakeMega(server: harness.server)
    _ = try await writer.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await writer.fetchNodes { _ in
      // The second writer needs the tree.
    }
    try await writer.remove(row.handle)
    try? await writer.logout()

    let reader = ItemStoreReader(url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
    _ = await waitUntil {
      (try? reader.item(row.identifier)) == nil
    }
    let stored = try? reader.item(row.identifier)
    #expect(
      await harness.engine.streaming.readAheadCount(for: row.identifier) == 1,
      "a missing row stopped the read-ahead; store row: \(String(describing: stored))"
    )
    harness.clock.advance(by: 31)
    #expect(
      await waitUntil { await harness.engine.streaming.readAheadCount(for: row.identifier) == 0 },
      "the read-ahead of a deleted item never stopped"
    )
  }

  @Test("STREAM-4: a new Version drops that version's read-ahead and cache")
  func aNewVersionDropsTheReadAheadAndCache() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    _ = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 0,
      length: 16 << 10,
      alignment: Self.alignment
    )

    let writer = FakeMega(server: harness.server)
    _ = try await writer.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await writer.fetchNodes { _ in
      // The second writer needs the tree, not its progress.
    }
    let local = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-stream-version-\(UUID().uuidString).bin")
    try Data(repeating: 0x7F, count: 64).write(to: local)
    defer { try? FileManager.default.removeItem(at: local) }
    _ = try await writer.uploadFile(
      at: local, named: "big.bin", in: StreamFixture.folderHandle)
    try? await writer.logout()

    #expect(
      await waitUntil {
        let count = await harness.engine.streaming.readAheadCount(for: row.identifier)
        let through = await harness.engine.streaming.fetchedThrough(
          for: row.identifier, handle: row.handle, from: 0)
        return count == 0 && through == nil
      },
      "the read-ahead or its cache outlived its content version"
    )
    #expect(await streamRows(harness).isEmpty)
  }
}
