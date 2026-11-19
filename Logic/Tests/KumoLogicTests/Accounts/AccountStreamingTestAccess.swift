@testable import KumoLogic

/// The read-aheads' state the streaming scenarios read. They live in the test
/// target so the app target declares no test-only API.
extension AccountStreaming {
  /// The read-aheads of one file.
  func readAheadCount(for item: ItemIdentifier) -> Int {
    readAheads.values.count { $0.item == item }
  }

  /// How far one file's cache holds contiguous bytes from `start`.
  func fetchedThrough(for item: ItemIdentifier, handle: MegaHandle, from start: Int64) -> Int64? {
    caches[StreamCacheKey(item: item, handle: handle)]?.contiguousEnd(from: start)
  }

  /// The landing requests still waiting for the system's fetch.
  func pendingLandingCount(for item: ItemIdentifier) -> Int {
    landings.count { $0.item == item }
  }
}
