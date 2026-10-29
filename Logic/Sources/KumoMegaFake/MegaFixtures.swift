import Foundation
import KumoLogic

/// The nodes one test Account's contract scenarios read. The fake is seeded with
/// this same fixture, and the SDK suite reads it from the account. Test data
/// only; no app or extension links this target.
public struct MegaFixture: Sendable, Equatable {
  public let account: MegaAccount
  public let rootHandle: MegaHandle
  public let folderHandle: MegaHandle
  public let fileHandle: MegaHandle
  public let nodes: [MegaNode]

  public init(
    account: MegaAccount,
    rootHandle: MegaHandle,
    folderHandle: MegaHandle,
    fileHandle: MegaHandle,
    nodes: [MegaNode]
  ) {
    self.account = account
    self.rootHandle = rootHandle
    self.folderHandle = folderHandle
    self.fileHandle = fileHandle
    self.nodes = nodes
  }

  public var rootNode: MegaNode? {
    node(rootHandle)
  }

  public var folderNode: MegaNode? {
    node(folderHandle)
  }

  public var fileNode: MegaNode? {
    node(fileHandle)
  }

  public func node(_ handle: MegaHandle) -> MegaNode? {
    nodes.first { $0.handle == handle }
  }

  /// The fixture's nodes whose parent is `handle`.
  public func children(of handle: MegaHandle) -> [MegaNode] {
    nodes.filter { $0.parent == handle }
  }
}

/// The two test Accounts' fixtures (issue #10). The handles, sizes, dates and
/// fingerprints were read from the accounts with the `kumo-mega` CLI on
/// 2026-10-29, so the SDK suite checks MEGA against the values the fake serves.
/// MEGA reports 0 for a folder's modification date and either INT64_MAX (the
/// root and its direct children) or -1 (deeper folders) for its size.
public enum MegaFixtures {
  public static let fakePassword = "kumo-fake-password"

  /// The sample tree's Cloud Drive root and `/Documents`, read from
  /// `kumo-test-mega`.
  public static let firstAccount = MegaFixture(
    account: MegaAccount(
      userHandle: MegaHandle(0x7cb8_5f91_3ebc_029f), email: "kudos-tutu-shady@duck.com"),
    rootHandle: MegaHandle(0x9114_9535_2093),
    folderHandle: MegaHandle(0x99b4_8940_3c57),
    fileHandle: MegaHandle(0x53b2_c176_ee42),
    nodes: [
      folder(
        handle: 0x9114_9535_2093, parent: nil, name: "Cloud Drive", size: Int64.max,
        created: 1_792_074_050),
      folder(
        handle: 0x99b4_8940_3c57, parent: 0x9114_9535_2093, name: "Documents", size: Int64.max,
        created: 1_792_118_607),
      folder(
        handle: 0xd130_c030_3eb2, parent: 0x9114_9535_2093, name: "Empty Folder", size: Int64.max,
        created: 1_792_118_607),
      folder(
        handle: 0x9898_d164_a802, parent: 0x9114_9535_2093, name: "Names With Spaces & Ünicode",
        size: Int64.max, created: 1_792_118_607),
      folder(
        handle: 0x4036_0970_acb3, parent: 0x9114_9535_2093, name: "Photos", size: Int64.max,
        created: 1_792_118_607),
      folder(
        handle: 0x999a_0c10_ae16, parent: 0x9114_9535_2093, name: "Videos", size: Int64.max,
        created: 1_792_118_607),
      folder(
        handle: 0x8b3c_d962_3aa7, parent: 0x99b4_8940_3c57, name: "Projects", size: -1,
        created: 1_792_118_607),
      folder(
        handle: 0x9b3a_0806_3a33, parent: 0x99b4_8940_3c57, name: "Reports", size: -1,
        created: 1_792_118_607),
      file(
        handle: 0x53b2_c176_ee42, parent: 0x99b4_8940_3c57, name: "budget.csv", size: 76,
        created: 1_792_118_608, modified: 1_792_118_555,
        fingerprint: "DAUw3oQ-fDOaGB1LBGHD3fPK1QQbj9Fq"),
      file(
        handle: 0x1a3a_8c60_aaf3, parent: 0x99b4_8940_3c57, name: "versioned.txt", size: 57,
        created: 1_792_118_654, modified: 1_792_118_654,
        fingerprint: "DATk1eouThUyRCn-saI53UpymAR-j9Fq"),
    ]
  )

  /// The second account's Cloud Drive root and its `Shared Read-only` folder,
  /// read from `kumo-test-mega-2`.
  public static let secondAccount = MegaFixture(
    account: MegaAccount(
      userHandle: MegaHandle(0x3d04_3788_539b_dad7), email: "swore-dweeb-thrash@duck.com"),
    rootHandle: MegaHandle(0x990e_0965_3a1c),
    folderHandle: MegaHandle(0x4092_cc15_ec89),
    fileHandle: MegaHandle(0x49ba_4167_2e0c),
    nodes: [
      folder(
        handle: 0x990e_0965_3a1c, parent: nil, name: "Cloud Drive", size: Int64.max,
        created: 1_792_118_019),
      folder(
        handle: 0x93bc_0117_fe58, parent: 0x990e_0965_3a1c, name: "Shared Full access",
        size: Int64.max,
        created: 1_792_118_701),
      folder(
        handle: 0x4092_cc15_ec89, parent: 0x990e_0965_3a1c, name: "Shared Read-only",
        size: Int64.max,
        created: 1_792_118_695),
      folder(
        handle: 0x931a_5067_a8a9, parent: 0x990e_0965_3a1c, name: "Shared Read-write",
        size: Int64.max,
        created: 1_792_118_697),
      folder(
        handle: 0xc810_0565_e8c9, parent: 0x4092_cc15_ec89, name: "Nested", size: -1,
        created: 1_792_118_696),
      file(
        handle: 0x49ba_4167_2e0c, parent: 0x4092_cc15_ec89, name: "budget.csv", size: 76,
        created: 1_792_118_696, modified: 1_792_118_555,
        fingerprint: "DAUw3oQ-fDOaGB1LBGHD3fPK1QQbj9Fq"),
    ]
  )

  public static let all = [firstAccount, secondAccount]

  private static func folder(
    handle: UInt64,
    parent: UInt64?,
    name: String,
    size: Int64,
    created: TimeInterval
  ) -> MegaNode {
    MegaNode(
      handle: MegaHandle(handle),
      parent: parent.map { MegaHandle($0) },
      name: name,
      kind: .folder,
      size: size,
      creationDate: Date(timeIntervalSince1970: created),
      modificationDate: Date(timeIntervalSince1970: 0),
      fingerprint: nil
    )
  }

  // The fields come straight from a MEGA node; a struct here would just rename them.
  // swiftlint:disable:next function_parameter_count
  private static func file(
    handle: UInt64,
    parent: UInt64,
    name: String,
    size: Int64,
    created: TimeInterval,
    modified: TimeInterval,
    fingerprint: String
  ) -> MegaNode {
    MegaNode(
      handle: MegaHandle(handle),
      parent: MegaHandle(parent),
      name: name,
      kind: .file,
      size: size,
      creationDate: Date(timeIntervalSince1970: created),
      modificationDate: Date(timeIntervalSince1970: modified),
      fingerprint: fingerprint
    )
  }
}
