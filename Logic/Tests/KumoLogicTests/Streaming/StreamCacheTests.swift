import Foundation
import Testing

@testable import KumoLogic

/// ADR-0018's cache: a range is only held when one contiguous extent covers
/// all of it, so bytes after a hole never stand in for the bytes before it.
@Suite("Stream cache", .serialized)
struct StreamCacheTests {
  private func makeCache() throws -> (StreamCache, URL) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-cache-\(UUID().uuidString)", isDirectory: true)
    let cache = try StreamCache(
      item: ItemIdentifier(rawValue: 1),
      handle: MegaHandle(0xAB),
      size: 1 << 20,
      path: directory.appendingPathComponent("cache")
    )
    return (cache, directory)
  }

  @Test func aRangeAcrossAHoleIsNotCovered() throws {
    let (cache, directory) = try makeCache()
    defer {
      cache.delete()
      try? FileManager.default.removeItem(at: directory)
    }
    _ = cache.append(MegaStreamChunk(offset: 0, data: Data(repeating: 0x11, count: 4)))
    _ = cache.append(MegaStreamChunk(offset: 8, data: Data(repeating: 0x22, count: 4)))

    #expect(cache.covers(0..<4))
    #expect(cache.covers(8..<12))
    #expect(!cache.covers(3..<9), "a range spanning the hole was reported as held")
    #expect(cache.contiguousEnd(from: 3) == 4)
    #expect(cache.contiguousEnd(from: 5) == 5)
    #expect(throws: (any Error).self) {
      try cache.clone(range: 3..<9, to: directory.appendingPathComponent("clone"))
    }
  }

  @Test func waitingInsideAHoleWaitsForItsStart() async throws {
    let (cache, directory) = try makeCache()
    defer {
      cache.delete()
      try? FileManager.default.removeItem(at: directory)
    }
    _ = cache.append(MegaStreamChunk(offset: 8, data: Data(repeating: 0x22, count: 4)))

    let call = UUID()
    let waiter = Task {
      try await cache.wait(until: 3..<9, call: call)
    }
    try await Task.sleep(for: .milliseconds(50))
    _ = cache.append(MegaStreamChunk(offset: 0, data: Data(repeating: 0x11, count: 8)))
    try await waiter.value
    #expect(cache.covers(3..<9))
  }

  @Test func failingOneCallLeavesTheCacheForAnother() async throws {
    let (cache, directory) = try makeCache()
    defer {
      cache.delete()
      try? FileManager.default.removeItem(at: directory)
    }
    _ = cache.append(MegaStreamChunk(offset: 0, data: Data(repeating: 0x11, count: 4)))

    let failed = UUID()
    let waiting = UUID()
    let first = Task {
      do {
        try await cache.wait(until: 0..<8, call: failed)
        return false
      } catch {
        return true
      }
    }
    let second = Task {
      try await cache.wait(until: 0..<8, call: waiting)
    }
    try await Task.sleep(for: .milliseconds(50))
    cache.fail(.readFailed("Incomplete"), calls: [failed])
    #expect(await first.value)
    #expect(cache.covers(0..<4), "the whole cache was failed for one reader")
    _ = cache.append(MegaStreamChunk(offset: 4, data: Data(repeating: 0x33, count: 4)))
    try await second.value
  }
}
