import Compression
import Foundation

/// The gzip container around raw DEFLATE, with a CRC-32 trailer. Foundation has
/// no gzip writer, and a sandboxed app cannot rely on spawning one.
enum Gzip {
  enum Failure: Error {
    case compression
  }

  static func compress(_ data: Data) throws -> Data {
    var output = Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])
    output.append(try deflate(data))
    var crc = crc32(data).littleEndian
    withUnsafeBytes(of: &crc) { output.append(contentsOf: $0) }
    var size = UInt32(truncatingIfNeeded: data.count).littleEndian
    withUnsafeBytes(of: &size) { output.append(contentsOf: $0) }
    return output
  }

  private static func deflate(_ data: Data) throws -> Data {
    if data.isEmpty {
      return Data([0x03, 0x00])
    }
    let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
    defer { stream.deallocate() }
    guard
      compression_stream_init(stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB)
        == COMPRESSION_STATUS_OK
    else {
      throw Failure.compression
    }
    defer { compression_stream_destroy(stream) }

    var output = Data()
    let bufferSize = 64 * 1024
    var buffer = [UInt8](repeating: 0, count: bufferSize)

    let status: compression_status = data.withUnsafeBytes { source in
      guard let sourceBase = source.bindMemory(to: UInt8.self).baseAddress else {
        return COMPRESSION_STATUS_ERROR
      }
      stream.pointee.src_ptr = sourceBase
      stream.pointee.src_size = data.count
      var result = COMPRESSION_STATUS_OK
      repeat {
        result = buffer.withUnsafeMutableBytes { destination -> compression_status in
          guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress else {
            return COMPRESSION_STATUS_ERROR
          }
          stream.pointee.dst_ptr = destinationBase
          stream.pointee.dst_size = bufferSize
          let step = compression_stream_process(
            stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
          if step == COMPRESSION_STATUS_OK || step == COMPRESSION_STATUS_END {
            output.append(destinationBase, count: bufferSize - stream.pointee.dst_size)
          }
          return step
        }
      } while result == COMPRESSION_STATUS_OK
      return result
    }

    guard status == COMPRESSION_STATUS_END else { throw Failure.compression }
    return output
  }

  private static let table: [UInt32] = (0..<256).map { index in
    var value = UInt32(index)
    for _ in 0..<8 {
      value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
    }
    return value
  }

  private static func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    data.withUnsafeBytes { bytes in
      for byte in bytes.bindMemory(to: UInt8.self) {
        crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
      }
    }
    return crc ^ 0xFFFF_FFFF
  }
}

/// Writes one process's JSON Lines file. It rolls when the UTC day changes or
/// the next line would pass 10 MB, and gzips the file it leaves behind.
final class FileLogDestination: LogDestination, @unchecked Sendable {
  static let maximumFileBytes = 10 * 1024 * 1024

  private let directory: URL
  private let process: String
  private let pid: Int32
  private let maximumBytes: Int
  private let clock: @Sendable () -> Date

  private var handle: FileHandle?
  private var activeURL: URL?
  private var activeDay: String?
  private var bytes = 0
  private var sequence = 0

  init(
    directory: URL,
    process: String,
    pid: Int32,
    maximumBytes: Int = FileLogDestination.maximumFileBytes,
    clock: @escaping @Sendable () -> Date = Date.init
  ) {
    self.directory = directory
    self.process = process
    self.pid = pid
    self.maximumBytes = maximumBytes
    self.clock = clock
  }

  func write(_ line: String) throws {
    let data = Data(line.utf8)
    let now = clock()
    if handle == nil {
      try open(at: now)
    } else if let activeURL, !FileManager.default.fileExists(atPath: activeURL.path) {
      // The app's tidy may delete a running process's file. Start a new one.
      try? handle?.close()
      handle = nil
      try open(at: now)
    }
    if shouldRoll(now: now, incoming: data.count) {
      try roll()
      try open(at: now)
    }
    try handle?.write(contentsOf: data)
    bytes += data.count
  }

  private func shouldRoll(now: Date, incoming: Int) -> Bool {
    guard bytes > 0 else { return false }
    if Self.day(now) != activeDay {
      return true
    }
    return bytes + incoming > maximumBytes
  }

  private func open(at date: Date) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var url: URL
    repeat {
      let name = "\(process)-\(pid)-\(Self.stamp(date))-\(sequence).jsonl"
      sequence += 1
      url = directory.appendingPathComponent(name)
    } while FileManager.default.fileExists(atPath: url.path)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    handle = try FileHandle(forWritingTo: url)
    activeURL = url
    activeDay = Self.day(date)
    bytes = 0
  }

  private func roll() throws {
    guard let handle, let activeURL else { return }
    try handle.close()
    self.handle = nil
    let data = try Data(contentsOf: activeURL)
    if !data.isEmpty {
      try Gzip.compress(data).write(to: activeURL.appendingPathExtension("gz"), options: .atomic)
    }
    try FileManager.default.removeItem(at: activeURL)
    self.activeURL = nil
    activeDay = nil
    bytes = 0
  }

  private static func day(_ date: Date) -> String {
    var seconds = time_t(date.timeIntervalSince1970)
    var brokenDown = tm()
    gmtime_r(&seconds, &brokenDown)
    var buffer = [CChar](repeating: 0, count: 16)
    strftime(&buffer, buffer.count, "%Y-%m-%d", &brokenDown)
    return String(bytes: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8)
      ?? ""
  }

  private static func stamp(_ date: Date) -> String {
    var seconds = time_t(date.timeIntervalSince1970)
    var brokenDown = tm()
    gmtime_r(&seconds, &brokenDown)
    var buffer = [CChar](repeating: 0, count: 24)
    strftime(&buffer, buffer.count, "%Y%m%dT%H%M%SZ", &brokenDown)
    return String(bytes: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8)
      ?? ""
  }
}

/// Deletes old logs. Only the app runs it; each extension process writes its
/// own file and leaves it to age out.
public enum LogHousekeeping {
  public static let maximumAge: TimeInterval = 14 * 24 * 60 * 60
  public static let maximumBytes: Int64 = 200 * 1024 * 1024

  public static func tidy(directory: URL, now: Date = Date()) throws {
    let manager = FileManager.default
    guard manager.fileExists(atPath: directory.path) else { return }
    struct LogFile {
      let url: URL
      let date: Date
      let size: Int64
    }

    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
    var files = try manager.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: keys,
      options: [.skipsHiddenFiles]
    ).compactMap { url -> LogFile? in
      guard url.pathExtension == "jsonl" || url.pathExtension == "gz" else { return nil }
      let values = try? url.resourceValues(forKeys: Set(keys))
      let date = values?.contentModificationDate ?? .distantPast
      let size = Int64(values?.fileSize ?? 0)
      return LogFile(url: url, date: date, size: size)
    }

    let cutoff = now.addingTimeInterval(-maximumAge)
    for file in files where file.date < cutoff {
      try? manager.removeItem(at: file.url)
    }
    files.removeAll { $0.date < cutoff }

    var total = files.reduce(Int64(0)) { $0 + $1.size }
    for file in files.sorted(by: { $0.date < $1.date }) where total > maximumBytes {
      try? manager.removeItem(at: file.url)
      total -= file.size
    }
  }
}
