import Foundation
import Testing

@testable import KumoLogic

/// DIAG-3: a stalled writer never blocks the caller, and the oldest lines it
/// drops are counted exactly.
@Suite("DIAG-3: the log writer queue")
struct LogPipelineTests {
  final class BlockingDestination: LogDestination, @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var lines: [String] = []
    private var firstWrite = true

    func write(_ line: String) throws {
      lock.lock()
      let blocks = firstWrite
      firstWrite = false
      lock.unlock()
      if blocks {
        entered.signal()
        release.wait()
      }
      lock.lock()
      lines.append(line)
      lock.unlock()
    }

    var written: [String] {
      lock.lock()
      defer { lock.unlock() }
      return lines
    }
  }

  @Test("a stalled writer drops the oldest lines without blocking")
  func stalledWriterDropsOldest() throws {
    let destination = BlockingDestination()
    let pipeline = LogPipeline(
      process: "test",
      capacity: 8,
      clock: Date.init,
      destination: destination
    )
    pipeline.enqueue(entry("first"))
    try #require(destination.entered.wait(timeout: .now() + 10) == .success)

    let overflow = 12
    let total = 8 + overflow
    defer { destination.release.signal() }
    let completed = enqueue(total, into: pipeline)
    #expect(completed, "enqueue blocked while the writer was stalled")
    guard completed else { return }
    destination.release.signal()
    pipeline.flush()

    let entries = decode(destination.written)
    let drops = entries.filter { $0["message"] as? String == "log lines dropped" }
    #expect(drops.count == 1, "writer wrote \(drops.count) drop records")
    let count = (drops.first?["fields"] as? [String: Any])?["count"] as? Int
    #expect(count == overflow, "recorded \(String(describing: count)) drops, expected \(overflow)")
    #expect(entries.count == 1 + 1 + (total - overflow))
  }

  /// Enqueues on another thread and gives up after ten seconds, so a blocking
  /// queue fails the test instead of hanging it.
  private func enqueue(_ count: Int, into pipeline: LogPipeline) -> Bool {
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      for index in 0..<count {
        pipeline.enqueue(entry("queued \(index)"))
      }
      done.signal()
    }
    return DispatchQueue.global().sync {
      done.wait(timeout: .now() + 10) == .success
    }
  }

  private func entry(_ message: String) -> LogEntry {
    LogEntry(level: .info, message: message, fields: [], source: nil, sdkTime: nil, sdk: false)
  }

  private func decode(_ lines: [String]) -> [[String: Any]] {
    lines.compactMap { line -> [String: Any]? in
      guard let data = line.data(using: .utf8) else { return nil }
      return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
  }
}
