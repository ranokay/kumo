import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0018's landing rule: a stopped read-ahead lands the bytes it fetched
/// beyond the last range it returned, the cache outlives the landing, and a new
/// Version drops everything.
@Suite("Account streaming landing", .serialized)
struct AccountStreamingLandingTests {
  private static let alignment: Int64 = 16 << 10
  private static let window: Int64 = (16 << 20) + (16 << 10)

  private func signIn(_ harness: Harness, path: [String]) async throws -> StoredItem {
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    return try #require(try await harness.engine.readRow(at: path.joined(separator: "/")))
  }

  /// One call that fetches its window, then the read-ahead left idle so the
  /// injected clock stops it.
  private func firstCall(_ harness: Harness, row: StoredItem) async throws -> StreamedContents {
    let streams = harness.server.streams
    streams.hold(row.handle)
    let call = Task {
      try await harness.engine.partialContents(
        item: row.identifier,
        call: UUID(),
        offset: 0,
        length: 16 << 10,
        alignment: Self.alignment
      )
    }
    #expect(await streams.waitUntilHeld(row.handle))
    streams.release(row.handle)
    let answer = try await call.value
    #expect(
      await waitUntil {
        (await harness.engine.streaming.fetchedThrough(
          for: row.identifier, handle: row.handle, from: 0) ?? 0) == Self.window
      },
      "the read-ahead did not finish its window"
    )
    harness.clock.advance(by: 31)
    #expect(
      await waitUntil { await harness.engine.streaming.readAheadCount(for: row.identifier) == 0 }
    )
    return answer
  }

  @Test(
    "STREAM-4: a stopped read-ahead lands its extra bytes and the cache goes once the landing is served"
  )
  func aStoppedReadAheadLandsAndServesTheLanding() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let answer = try await firstCall(harness, row: row)

    let landing = try #require(harness.manager.rangedDownloadRequests.first)
    #expect(harness.manager.rangedDownloadRequests.count == 1)
    #expect(landing.item == row.identifier.hex)
    #expect(landing.offset == answer.length, "the landing did not start where the answer ended")
    #expect(landing.length == Self.window - answer.length)
    #expect(
      await harness.engine.streaming.fetchedThrough(
        for: row.identifier, handle: row.handle, from: 0) != nil,
      "the cache went before the landing was served"
    )
    #expect(await streamRows(harness).isEmpty, "the Streaming row outlived its read-ahead")
    #expect(
      harness.engine.history.recent(now: harness.clock.now).allSatisfy { $0.direction != .stream },
      "a stream left a history row"
    )

    // The system's follow-up fetch for the landed range is answered from the
    // cache, with no new read-ahead and no Streaming row.
    let started = harness.server.streams.startedStreams
    let served = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: landing.offset,
      length: landing.length,
      alignment: Self.alignment
    )
    #expect(served.offset == landing.offset)
    #expect(served.length == landing.length)
    #expect(
      StreamFixture.bytes(inFileAt: served.path, at: served.offset, length: served.length)
        == StreamFixture.bytes(at: served.offset, length: served.length)
    )
    #expect(harness.server.streams.startedStreams == started, "the landing started a new read")
    #expect(await streamRows(harness).isEmpty, "the landing made a Streaming row")
    #expect(
      await harness.engine.streaming.fetchedThrough(
        for: row.identifier, handle: row.handle, from: 0) == nil,
      "the cache stayed after the landing was served"
    )
    #expect(await harness.engine.streaming.pendingLandingCount(for: row.identifier) == 0)
  }

  @Test("STREAM-4: a landing the system never fetches still lets the cache go after its bound")
  func aLandingThatNeverArrivesStillReleasesTheCache() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    _ = try await firstCall(harness, row: row)
    #expect(harness.manager.rangedDownloadRequests.count == 1)
    #expect(
      await harness.engine.streaming.fetchedThrough(
        for: row.identifier, handle: row.handle, from: 0) != nil
    )

    harness.clock.advance(by: 61)
    #expect(
      await waitUntil {
        await harness.engine.streaming.fetchedThrough(
          for: row.identifier, handle: row.handle, from: 0) == nil
      },
      "the cache stayed past the landing's bound"
    )
    #expect(await harness.engine.streaming.pendingLandingCount(for: row.identifier) == 0)
  }

  @Test("STREAM-4: a read-ahead with nothing beyond its answer lands nothing")
  func aReadAheadWithNothingExtraLandsNothing() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "small.bin"])

    let answer = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 0,
      length: 16 << 10,
      alignment: Self.alignment
    )
    #expect(answer.length == StreamFixture.smallSize)
    harness.clock.advance(by: 31)
    #expect(
      await waitUntil { await harness.engine.streaming.readAheadCount(for: row.identifier) == 0 }
    )
    #expect(
      harness.manager.rangedDownloadRequests.isEmpty,
      "a read-ahead with nothing beyond its answer still landed a range"
    )
    #expect(
      await harness.engine.streaming.fetchedThrough(
        for: row.identifier, handle: row.handle, from: 0) == nil
    )
  }

  @Test("STREAM-4: cancelling a call stops its read-ahead and lands its extra bytes")
  func cancellingACallStopsItsReadAhead() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let streams = harness.server.streams
    streams.hold(row.handle)
    let offset: Int64 = 20 << 20
    let call = UUID()
    let task = Task {
      do {
        _ = try await harness.engine.partialContents(
          item: row.identifier,
          call: call,
          offset: offset,
          length: 4 << 20,
          alignment: Self.alignment
        )
        return false
      } catch StreamFailure.cancelled {
        return true
      } catch {
        return false
      }
    }
    #expect(await streams.waitUntilHeld(row.handle))
    streams.release(row.handle)
    #expect(
      await waitUntil {
        let through = await harness.engine.streaming.fetchedThrough(
          for: row.identifier, handle: row.handle, from: offset)
        return (through ?? offset) > offset
      },
      "the cancelled read-ahead fetched nothing to land"
    )
    await harness.engine.cancelPartialContents(item: row.identifier, call: call)
    #expect(await task.value, "the cancelled call did not answer cancelled")
    #expect(
      await waitUntil { await harness.engine.streaming.readAheadCount(for: row.identifier) == 0 }
    )
    #expect(harness.manager.rangedDownloadRequests.count == 1)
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

  @Test("STREAM-4: a call the system cancelled before it reached the engine answers cancelled")
  func aCancelBeforeRegistrationAnswersCancelled() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let call = UUID()
    await harness.engine.cancelPartialContents(item: row.identifier, call: call)

    do {
      _ = try await harness.engine.partialContents(
        item: row.identifier,
        call: call,
        offset: 0,
        length: 16 << 10,
        alignment: Self.alignment
      )
      Issue.record("the cancelled call answered a range")
    } catch StreamFailure.cancelled {
      // The cancel won the race, as the system's can.
    }
    #expect(harness.server.streams.startedStreams == 0, "the cancelled call started a read")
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

    // The second reader's first read fails.
    streams.failNextRead(row.handle, at: 0)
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
