import Foundation

/// One line waiting for the writer. Kumo's own lines carry typed fields; the
/// SDK's carry its source and time and are flagged so the export can treat
/// them differently.
struct LogEntry: Sendable {
  enum Level: String, Sendable {
    case debug
    case info
    case warning
    case error
  }

  var level: Level
  var message: String
  var fields: [LogField]
  var source: String?
  var sdkTime: String?
  var sdk: Bool
}

/// The destination a scrubbed, stamped line reaches. It exists so the writer
/// can be stalled in a test without touching the filesystem.
protocol LogDestination: AnyObject, Sendable {
  func write(_ line: String) throws
}

/// Scrubs each line, stamps it in UTC and appends it to the process's JSON
/// Lines file. Enqueuing never waits for disk.
final class LogPipeline: @unchecked Sendable {
  private let process: String
  private let pid: Int32
  private let capacity: Int
  private let scrubber: LogScrubber
  private let destination: any LogDestination
  private let clock: @Sendable () -> Date
  private let mirror: (@Sendable (LogEntry) -> Void)?

  private let condition = NSCondition()
  private var queue: [LogEntry] = []
  private var dropped = 0
  private var writing = false
  private var stopping = false

  convenience init(
    process: String,
    directory: URL,
    capacity: Int = 4096,
    clock: @escaping @Sendable () -> Date = Date.init,
    mirror: (@Sendable (LogEntry) -> Void)? = nil
  ) {
    self.init(
      process: process,
      capacity: capacity,
      clock: clock,
      destination: FileLogDestination(directory: directory, process: process, pid: getpid()),
      mirror: mirror
    )
  }

  init(
    process: String,
    capacity: Int,
    clock: @escaping @Sendable () -> Date,
    destination: any LogDestination,
    mirror: (@Sendable (LogEntry) -> Void)? = nil
  ) {
    self.process = process
    self.pid = getpid()
    self.capacity = max(capacity, 1)
    self.clock = clock
    self.scrubber = LogScrubber()
    self.destination = destination
    self.mirror = mirror

    let thread = Thread { [weak self] in
      self?.run()
    }
    thread.name = "Kumo log writer"
    thread.start()
  }

  /// Appends to the queue and returns. When the queue is full, the oldest
  /// lines go and `dropped` remembers how many.
  func enqueue(_ entry: LogEntry) {
    condition.lock()
    if queue.count >= capacity {
      let overflow = queue.count - capacity + 1
      queue.removeFirst(overflow)
      dropped += overflow
    }
    queue.append(entry)
    condition.signal()
    condition.unlock()
  }

  /// Waits until everything enqueued so far has reached the destination. Tests
  /// and the app's quit path use it; the SDK's callback never does.
  func flush() {
    condition.lock()
    while !queue.isEmpty || writing {
      condition.wait(until: Date().addingTimeInterval(0.05))
    }
    condition.unlock()
  }

  private func run() {
    while true {
      condition.lock()
      while queue.isEmpty && !stopping {
        condition.wait()
      }
      if queue.isEmpty && stopping {
        condition.unlock()
        return
      }
      let batch = queue
      queue.removeAll(keepingCapacity: true)
      let droppedNow = dropped
      dropped = 0
      writing = true
      condition.unlock()

      if droppedNow > 0 {
        write(
          LogEntry(
            level: .warning,
            message: "log lines dropped",
            fields: [.count(droppedNow)],
            source: nil,
            sdkTime: nil,
            sdk: false
          )
        )
      }
      for entry in batch {
        write(entry)
      }

      condition.lock()
      writing = false
      condition.broadcast()
      condition.unlock()
    }
  }

  private func write(_ entry: LogEntry) {
    let date = clock()
    var object: [String: Any] = [
      "timestamp": Self.timestamp(date),
      "process": process,
      "pid": Int(pid),
      "level": entry.level.rawValue,
      "message": scrubber.scrub(entry.message),
    ]
    if !entry.fields.isEmpty {
      object["fields"] = scrub(fieldsObject(entry.fields))
    }
    if let source = entry.source, !source.isEmpty {
      object["source"] = scrubber.scrub(source)
    }
    if entry.sdk {
      object["sdk"] = true
      if let sdkTime = entry.sdkTime, !sdkTime.isEmpty {
        object["sdk_time"] = scrubber.scrub(sdkTime)
      }
    }
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: object,
        options: [.sortedKeys, .withoutEscapingSlashes]
      ),
      let line = String(data: data, encoding: .utf8)
    else {
      return
    }
    try? destination.write(line + "\n")
    mirror?(entry)
  }

  private func fieldsObject(_ fields: [LogField]) -> [String: Any] {
    var object: [String: Any] = [:]
    for field in fields {
      let value = field.jsonValue
      if let existing = object[field.key] {
        if var values = existing as? [Any] {
          values.append(value)
          object[field.key] = values
        } else {
          object[field.key] = [existing, value]
        }
      } else {
        object[field.key] = value
      }
    }
    return object
  }

  private func scrub(_ value: Any) -> Any {
    if let text = value as? String {
      return scrubber.scrub(text)
    }
    if let object = value as? [String: Any] {
      return object.mapValues { scrub($0) }
    }
    if let array = value as? [Any] {
      return array.map { scrub($0) }
    }
    return value
  }

  /// `2026-10-30T09:24:20.123Z`, always UTC.
  static func timestamp(_ date: Date) -> String {
    var seconds = time_t(date.timeIntervalSince1970.rounded(.down))
    var brokenDown = tm()
    gmtime_r(&seconds, &brokenDown)
    var buffer = [CChar](repeating: 0, count: 32)
    strftime(&buffer, buffer.count, "%Y-%m-%dT%H:%M:%S", &brokenDown)
    let interval = date.timeIntervalSince1970
    let milliseconds = Int((interval - interval.rounded(.down)) * 1000)
    let text =
      String(
        bytes: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8)
      ?? ""
    return "\(text).\(String(format: "%03d", milliseconds))Z"
  }
}
