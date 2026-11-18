import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0018's read-ahead through the Account engine seam: the range each call
/// returns, one read-ahead per reader with its limits, and a range past the
/// file's end. The fake MEGA's streams are held and released, and the injected
/// clock drives the 30-second rules.
@Suite("Account streaming", .serialized)
struct AccountStreamingTests {
  private static let alignment: Int64 = 16 << 10

  private func signIn(_ harness: Harness, path: [String]) async throws -> StoredItem {
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    return try #require(try await harness.engine.readRow(at: path.joined(separator: "/")))
  }

  @Test("STREAM-1: a call returns everything fetched from its start once its range is in")
  func aCallReturnsEverythingFetchedFromItsStart() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let streams = harness.server.streams
    // A buffer size that is not a multiple of the call's alignment, as the
    // SDK's own buffers need not be.
    streams.setChunkBytes(100_000)
    streams.hold(row.handle)

    let first = Task {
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
    let answer = try await first.value

    #expect(answer.offset == 0)
    #expect(answer.length >= 16 << 10, "the answer did not cover the requested range")
    #expect(
      answer.length <= (16 << 20) + Self.alignment,
      "the read-ahead went more than 16 MiB past the last range")
    #expect(answer.offset % Self.alignment == 0, "the answer's start is not aligned")
    #expect(
      answer.length % Self.alignment == 0 || answer.offset + answer.length == StreamFixture.bigSize,
      "the answer's end is neither aligned nor the file's end")
    #expect(
      StreamFixture.bytes(inFileAt: answer.path, at: answer.offset, length: answer.length)
        == StreamFixture.bytes(at: answer.offset, length: answer.length),
      "the answered bytes are not the file's"
    )

    // The read-ahead finishes its window, then a second call inside it returns
    // everything from its own start.
    let window = (16 << 20) + (16 << 10)
    #expect(
      await waitUntil {
        (await harness.engine.streaming.fetchedThrough(
          for: row.identifier, handle: row.handle, from: 0) ?? 0) == window
      },
      "the read-ahead did not fetch its 16 MiB window"
    )
    let second = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 1 << 20,
      length: 64 << 10,
      alignment: Self.alignment
    )
    #expect(second.offset == 1 << 20)
    #expect(
      second.length == window - (1 << 20),
      "the call returned \(second.length) bytes instead of everything fetched from its start"
    )
    #expect(second.length % Self.alignment == 0, "the second answer's end is not aligned")
    #expect(
      StreamFixture.bytes(inFileAt: second.path, at: second.offset, length: second.length)
        == StreamFixture.bytes(at: second.offset, length: second.length)
    )
  }

  @Test("STREAM-1: a file of 16 MiB or less comes back whole on its first call")
  func aSmallFileComesBackWhole() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "small.bin"])

    let answer = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 0,
      length: 64 << 10,
      alignment: Self.alignment
    )
    #expect(answer.offset == 0)
    #expect(answer.length == StreamFixture.smallSize, "the small file did not come back whole")
    #expect(
      StreamFixture.bytes(inFileAt: answer.path, at: answer.offset, length: answer.length)
        == StreamFixture.bytes(at: answer.offset, length: answer.length)
    )
  }

  @Test("STREAM-1: a small file comes back whole even when the first call starts past its start")
  func aSmallFileComesBackWholeFromANonzeroOffset() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "small.bin"])

    let answer = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 1 << 20,
      length: 64 << 10,
      alignment: Self.alignment
    )
    #expect(answer.offset == 0, "the answer did not start at the file's first byte")
    #expect(answer.length == StreamFixture.smallSize, "the small file did not come back whole")
    #expect(
      StreamFixture.bytes(inFileAt: answer.path, at: 0, length: answer.length)
        == StreamFixture.bytes(at: 0, length: answer.length)
    )
  }

  @Test(
    "STREAM-1: a call whose range has not arrived after 30 seconds fails and the read-ahead carries on"
  )
  func aCallThatWaitsThirtySecondsFails() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let streams = harness.server.streams
    streams.hold(row.handle)

    let call = Task {
      do {
        _ = try await harness.engine.partialContents(
          item: row.identifier,
          call: UUID(),
          offset: 0,
          length: 16 << 10,
          alignment: Self.alignment
        )
        return false
      } catch StreamFailure.noProgress {
        return true
      } catch {
        return false
      }
    }
    #expect(await streams.waitUntilHeld(row.handle))
    harness.clock.advance(by: 31)
    #expect(await call.value, "the call did not fail with no progress")
    #expect(
      await harness.engine.streaming.readAheadCount(for: row.identifier) == 1,
      "the read-ahead stopped with its call"
    )
    #expect(await streamRows(harness).count == 1, "the Streaming row went with the failed call")

    // The read-ahead still reads: releasing the stream advances the window.
    streams.release(row.handle)
    #expect(
      await waitUntil {
        let through = await harness.engine.streaming.fetchedThrough(
          for: row.identifier, handle: row.handle, from: 0)
        return (through ?? 0) > 0
      },
      "the read-ahead stopped reading after its call timed out"
    )
    harness.clock.advance(by: 31)
    #expect(
      await waitUntil { await harness.engine.streaming.readAheadCount(for: row.identifier) == 0 }
    )
  }

  @Test("STREAM-2: a file keeps four read-aheads and the fifth stops the least recently used")
  func aFileKeepsFourReadAheads() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let streams = harness.server.streams

    // Offsets 20 MiB apart start a read-ahead each, because neither a window
    // nor a cache covers the next one.
    for index in 0..<5 {
      let offset = Int64(index) * (20 << 20)
      streams.hold(row.handle)
      let call = Task {
        try await harness.engine.partialContents(
          item: row.identifier,
          call: UUID(),
          offset: offset,
          length: 16 << 10,
          alignment: Self.alignment
        )
      }
      #expect(await streams.waitUntilHeld(row.handle))
      streams.release(row.handle)
      let answer = try await call.value
      #expect(answer.offset == offset, "the call did not answer from its own start")
    }

    #expect(
      await harness.engine.streaming.readAheadCount(for: row.identifier) == 4,
      "the file kept more or fewer than four read-aheads"
    )
    #expect(
      streams.maxConcurrentStreams(for: row.handle) <= 4,
      "the file ran more stream reads than it had read-aheads"
    )
    let landings = harness.manager.rangedDownloadRequests
    #expect(landings.count == 1, "the fifth read-ahead did not stop exactly one")
    #expect(landings.first?.item == row.identifier.hex)
    // Only the read-ahead of the first call lies below 20 MiB, so a landing
    // there is the least recently used one.
    let landing = try #require(landings.first)
    #expect(
      landing.offset < 20 << 20,
      "the fifth read-ahead stopped one that was not the least recently used"
    )
    #expect(landing.offset + landing.length <= (16 << 20) + (16 << 10))
    await harness.engine.streaming.deleteAllCaches()
  }

  @Test("STREAM-2: an Account keeps eight read-aheads and the ninth stops the least recently used")
  func anAccountKeepsEightReadAheads() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture(smallFileCount: 9))
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let streams = harness.server.streams
    var calls: [StreamCall] = []
    for index in 0..<9 {
      let handle = StreamFixture.smallReaderHandle(index)
      let row = try #require(try await harness.engine.readRow(at: "Streams/reader-\(index).bin"))
      streams.hold(handle)
      let call = UUID()
      let task = Task {
        try await harness.engine.partialContents(
          item: row.identifier,
          call: call,
          offset: 0,
          length: 16 << 10,
          alignment: Self.alignment
        )
      }
      calls.append(StreamCall(item: row.identifier, call: call, task: task))
      #expect(await streams.waitUntilHeld(handle))
    }

    #expect(
      streams.maxConcurrentStreams == 8,
      "the Account ran \(streams.maxConcurrentStreams) stream reads at once"
    )
    var readAheads = 0
    for entry in calls {
      readAheads += await harness.engine.streaming.readAheadCount(for: entry.item)
    }
    #expect(readAheads == 8, "the Account kept \(readAheads) read-aheads")

    // The Account's ninth read-ahead stopped the first reader's while its
    // call waited, so that call fails as stopped, not as a Version change.
    var evicted: StreamFailure?
    do {
      _ = try await calls[0].task.value
    } catch let failure as StreamFailure {
      evicted = failure
    }
    #expect(
      evicted == .stopped,
      "the evicted reader's call failed with \(String(describing: evicted))")
    for entry in calls.dropFirst() {
      await harness.engine.cancelPartialContents(item: entry.item, call: entry.call)
      _ = try? await entry.task.value
    }
    await harness.engine.streaming.deleteAllCaches()
  }

  @Test(
    "STREAM-2: the file limit stops the least recently used one even while it has a waiting call")
  func theFileLimitStopsTheOldestReaderWithACallWaiting() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let streams = harness.server.streams

    // The first reader is the least recently used and its call keeps waiting,
    // so only a strict LRU choice may stop it.
    streams.holdNextRead(row.handle)
    let first = Task {
      try await harness.engine.partialContents(
        item: row.identifier,
        call: UUID(),
        offset: 0,
        length: 16 << 10,
        alignment: Self.alignment
      )
    }
    #expect(await streams.waitUntilHeld(row.handle))

    for index in 1...3 {
      let answer = try await harness.engine.partialContents(
        item: row.identifier,
        call: UUID(),
        offset: Int64(index) * (20 << 20),
        length: 16 << 10,
        alignment: Self.alignment
      )
      #expect(answer.offset == Int64(index) * (20 << 20))
    }

    let fifth = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: 80 << 20,
      length: 16 << 10,
      alignment: Self.alignment
    )
    #expect(fifth.offset == 80 << 20)
    // Only the strict least recently used choice stops the reader whose call
    // is still waiting; skipping busy read-aheads would stop an idle one.
    do {
      _ = try await first.value
      Issue.record("the evicted reader's call answered a range")
    } catch StreamFailure.stopped {
      // The file's fifth read-ahead stopped this reader, as ADR-0018's
      // limit says.
    }
    await harness.engine.streaming.deleteAllCaches()
  }

  @Test("STREAM-3: a range past the end gets the last block aligned to the call's alignment")
  func aRangePastTheEndGetsTheLastAlignedBlock() async throws {
    let harness = try makeHarness(fixture: StreamFixture.fixture())
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let row = try await signIn(harness, path: ["Streams", "big.bin"])
    let alignment: Int64 = 4096
    let size = StreamFixture.bigSize
    let lastStart = size - (size % alignment)

    let answer = try await harness.engine.partialContents(
      item: row.identifier,
      call: UUID(),
      offset: size + alignment,
      length: alignment,
      alignment: alignment
    )
    #expect(answer.offset == lastStart, "the answer did not start at the last aligned block")
    #expect(answer.length == size - lastStart)
    #expect(answer.length > 0, "the answer was zero bytes long")
    #expect(
      StreamFixture.bytes(inFileAt: answer.path, at: answer.offset, length: answer.length)
        == StreamFixture.bytes(at: answer.offset, length: answer.length)
    )
    await harness.engine.streaming.deleteAllCaches()
  }
}

/// One parked partial call in STREAM-2's nine-file case.
private struct StreamCall {
  let item: ItemIdentifier
  let call: UUID
  let task: Task<StreamedContents, any Error>
}
