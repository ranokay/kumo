import Foundation
import KumoMegaFake

@testable import KumoLogic

/// The fixture the streaming scenarios read: a `Streams` folder with one file
/// bigger than the 16 MiB read-ahead, one of 8 MiB that comes back whole, and
/// small files that give the Account more than its eight read-aheads. The big
/// files carry no fixture bytes, so the fake serves an offset-derived pattern
/// and the tests hold no hundreds of megabytes. Test data only.
enum StreamFixture {
  static let folderHandle = MegaHandle(0x5721_0000_0000_0001)
  static let bigHandle = MegaHandle(0x5721_0000_0000_0002)
  static let smallHandle = MegaHandle(0x5721_0000_0000_0003)
  static let firstSmallReaderHandle = MegaHandle(0x5721_0000_0000_0010)

  static let bigSize: Int64 = (100 << 20) + 1234
  static let smallSize: Int64 = 8 << 20

  /// The byte the fake serves at `offset` for a file with no fixture bytes; it
  /// matches `FakeMegaServer.streamBytes`.
  static func byte(at offset: Int64) -> UInt8 {
    UInt8(truncatingIfNeeded: offset &* 31)
  }

  static func bytes(at offset: Int64, length: Int64) -> Data {
    Data((0..<Int(length)).map { byte(at: offset + Int64($0)) })
  }

  /// The bytes a served clone holds at their file offsets, read back the way
  /// the system reads them.
  static func bytes(inFileAt url: URL, at offset: Int64, length: Int64) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    do {
      try handle.seek(toOffset: UInt64(offset))
      return try handle.read(upToCount: Int(length))
    } catch {
      return nil
    }
  }

  /// A copy of the first Account's tree with the streaming files added, and
  /// `folderHandle` pointing at the new folder.
  static func fixture(smallFileCount: Int = 0) -> MegaFixture {
    let base = MegaFixtures.firstAccount
    let created = Date(timeIntervalSince1970: 1_800_000_000)
    let folder = MegaNode(
      handle: folderHandle,
      parent: base.rootHandle,
      name: "Streams",
      kind: .folder,
      size: nil,
      creationDate: created,
      modificationDate: nil,
      fingerprint: nil
    )
    func file(_ handle: MegaHandle, _ name: String, _ size: Int64) -> MegaNode {
      MegaNode(
        handle: handle,
        parent: folderHandle,
        name: name,
        kind: .file,
        size: size,
        creationDate: created,
        modificationDate: created,
        fingerprint: nil
      )
    }
    var nodes =
      base.nodes + [
        folder,
        file(bigHandle, "big.bin", bigSize),
        file(smallHandle, "small.bin", smallSize),
      ]
    for index in 0..<smallFileCount {
      nodes.append(
        file(
          MegaHandle(firstSmallReaderHandle.rawValue + UInt64(index)),
          "reader-\(index).bin",
          256 << 10
        )
      )
    }
    return MegaFixture(
      identity: .init(
        account: base.account,
        rootHandle: base.rootHandle,
        rubbishNode: base.rubbishNode,
        folderHandle: folderHandle,
        fileHandle: bigHandle
      ),
      contents: .init(
        nodes: nodes,
        fileContents: base.fileContents,
        images: base.images,
        imageFileHandle: nil,
        cancelFileHandle: nil
      )
    )
  }

  static func smallReaderHandle(_ index: Int) -> MegaHandle {
    MegaHandle(firstSmallReaderHandle.rawValue + UInt64(index))
  }
}

/// The Streaming row one Account shows, or nil when none runs.
func streamRows(_ harness: Harness) async -> [LiveTransfer] {
  await harness.engine.streamingTransfers().filter { $0.direction == .stream }
}

/// Waits on wall time for a condition the engine's async work sets.
func waitUntil(
  timeout: TimeInterval = 10,
  _ condition: () async -> Bool
) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return await condition()
}
