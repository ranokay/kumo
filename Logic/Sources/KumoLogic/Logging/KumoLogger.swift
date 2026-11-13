import Foundation
import os

/// Kumo's only logging API. It appends a JSON Lines record for the Diagnostics
/// export and mirrors the same event to unified logging under the app's bundle
/// ID. Personal values reach unified logging only as one `.private` summary and
/// reach the file only as typed `LogField`s.
public final class KumoLogger: @unchecked Sendable {
  /// One logger per process. fileproviderd can host several extension
  /// instances, or replace one after `invalidate`, and they all write through
  /// this instance so the process keeps one file and one writer thread.
  public static let shared = KumoLogger(
    process: Bundle.main.bundleIdentifier?.hasSuffix(".fileprovider") == true
      ? "extension"
      : "app"
  )

  public let process: String

  private static let mirrorScrubber = LogScrubber()

  private let lock = NSLock()
  private var pipeline: LogPipeline?
  private let osLogger: Logger

  public init(
    process: String,
    directory: URL? = nil,
    capacity: Int = 4096,
    clock: @escaping @Sendable () -> Date = Date.init
  ) {
    self.process = process
    self.osLogger = Logger(subsystem: Variant.logSubsystem(), category: process)
    if let directory {
      let osLogger = self.osLogger
      pipeline = LogPipeline(
        process: process,
        directory: directory,
        capacity: capacity,
        clock: clock,
        mirror: { entry in Self.mirror(entry, to: osLogger) }
      )
    }
  }

  /// Starts the file writer once. A process that logs before it knows its app
  /// group still reaches unified logging; later lines reach both.
  public func start(directory: URL, capacity: Int = 4096) {
    lock.lock()
    defer { lock.unlock() }
    guard pipeline == nil else { return }
    let osLogger = self.osLogger
    pipeline = LogPipeline(
      process: process,
      directory: directory,
      capacity: capacity,
      mirror: { entry in Self.mirror(entry, to: osLogger) }
    )
  }

  public func debug(_ message: LogMessage, _ fields: LogField...) {
    log(.debug, message, fields)
  }

  public func info(_ message: LogMessage, _ fields: LogField...) {
    log(.info, message, fields)
  }

  public func warning(_ message: LogMessage, _ fields: LogField...) {
    log(.warning, message, fields)
  }

  public func error(_ message: LogMessage, _ fields: LogField...) {
    log(.error, message, fields)
  }

  /// One line from the MEGA SDK's logger. The SDK's callback reaches here on
  /// its own thread, so this only queues.
  public func logSDK(
    time: String,
    level: Int,
    source: String,
    message: String,
    account: String?
  ) {
    var fields: [LogField] = []
    if let account, !account.isEmpty {
      fields.append(.account(account))
    }
    let entry = LogEntry(
      level: Self.level(fromSDK: level),
      message: message,
      fields: fields,
      source: source,
      sdkTime: time,
      sdk: true
    )
    enqueue(entry)
  }

  /// Waits until every queued line reached disk. Tests and the app's quit
  /// path use it.
  public func flush() {
    lock.lock()
    let pipeline = self.pipeline
    lock.unlock()
    pipeline?.flush()
  }

  private func log(_ level: LogEntry.Level, _ message: LogMessage, _ fields: [LogField]) {
    let entry = LogEntry(
      level: level,
      message: message.text,
      fields: fields,
      source: nil,
      sdkTime: nil,
      sdk: false
    )
    enqueue(entry)
  }

  private func enqueue(_ entry: LogEntry) {
    lock.lock()
    let pipeline = self.pipeline
    lock.unlock()
    if let pipeline {
      pipeline.enqueue(entry)
    } else {
      Self.mirror(entry, to: osLogger)
    }
  }

  /// The unified-logging half. It runs on the writer thread, never in the SDK's
  /// callback, and personal values travel as one `.private` value.
  private static func mirror(_ entry: LogEntry, to logger: Logger) {
    let summary = mirrorScrubber.scrub(
      entry.fields.map(\.mirrorText).joined(separator: " ")
    )
    let message = mirrorScrubber.scrub(entry.message)
    let type = osLogType(entry.level)
    if entry.sdk {
      // SDK messages can hold file names and paths in clear (ADR-0011).
      logger.log(level: type, "\(message, privacy: .private)")
    } else if summary.isEmpty {
      logger.log(level: type, "\(message, privacy: .public)")
    } else {
      logger.log(level: type, "\(message, privacy: .public) \(summary, privacy: .private)")
    }
  }

  private static func level(fromSDK level: Int) -> LogEntry.Level {
    switch level {
    case 0, 1: return .error
    case 2: return .warning
    case 3: return .info
    default: return .debug
    }
  }

  private static func osLogType(_ level: LogEntry.Level) -> OSLogType {
    switch level {
    case .debug: return .debug
    case .info: return .info
    case .warning: return .default
    case .error: return .error
    }
  }
}
