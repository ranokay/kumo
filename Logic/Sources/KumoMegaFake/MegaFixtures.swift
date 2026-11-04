import Foundation
import KumoLogic

/// MEGA's two images for a file. The fake serves these bytes; the SDK contract
/// only checks that MEGA's answer is an image of that shape, because the real
/// images differ from these (`docs/research/mega-thumbnails.md`). A nil image
/// is one MEGA does not hold for the file.
public struct MegaFileImages: Sendable, Equatable {
  public let preview: Data?
  public let thumbnail: Data?

  public init(preview: Data?, thumbnail: Data?) {
    self.preview = preview
    self.thumbnail = thumbnail
  }
}

/// The nodes one test Account's contract scenarios read. The fake is seeded with
/// this same fixture, and the SDK suite reads it from the account. Test data
/// only; no app or extension links this target.
public struct MegaFixture: Sendable, Equatable {
  public let account: MegaAccount
  public let rootHandle: MegaHandle
  /// The Account's Rubbish Bin root. It is a root too, so its parent is nil and
  /// it is not one of `nodes`, which hold the Cloud Drive's subtree.
  public let rubbishNode: MegaNode
  public let folderHandle: MegaHandle
  public let fileHandle: MegaHandle
  public let nodes: [MegaNode]
  /// The bytes the test accounts hold for a file, where a contract scenario
  /// compares the downloaded content. A large sample can have none.
  public let fileContents: [MegaHandle: Data]
  /// The images the fake holds, keyed by node handle. The sample tree has none
  /// for the fixture's `fileHandle`.
  public let images: [MegaHandle: MegaFileImages]
  /// A file MEGA holds both images for, or nil when the Account has none.
  public let imageFileHandle: MegaHandle?
  /// A file large enough that a download is still running when a test cancels
  /// it, or nil when the Account has none.
  public let cancelFileHandle: MegaHandle?
  /// The storage figures the fake reports for the Account. The shape matters
  /// to the contract: the sample tree gives every test Account some used space,
  /// and neither is full.
  public let accountDetails: MegaAccountDetails
  /// The storage state the fake reports until a test changes it.
  public let storageState: MegaStorageState

  public struct Identity: Sendable {
    public let account: MegaAccount
    public let rootHandle: MegaHandle
    public let rubbishNode: MegaNode
    public let folderHandle: MegaHandle
    public let fileHandle: MegaHandle

    public init(
      account: MegaAccount,
      rootHandle: MegaHandle,
      rubbishNode: MegaNode,
      folderHandle: MegaHandle,
      fileHandle: MegaHandle
    ) {
      self.account = account
      self.rootHandle = rootHandle
      self.rubbishNode = rubbishNode
      self.folderHandle = folderHandle
      self.fileHandle = fileHandle
    }
  }

  public struct Contents: Sendable {
    public let nodes: [MegaNode]
    public let fileContents: [MegaHandle: Data]
    public let images: [MegaHandle: MegaFileImages]
    public let imageFileHandle: MegaHandle?
    public let cancelFileHandle: MegaHandle?

    public init(
      nodes: [MegaNode],
      fileContents: [MegaHandle: Data] = [:],
      images: [MegaHandle: MegaFileImages] = [:],
      imageFileHandle: MegaHandle? = nil,
      cancelFileHandle: MegaHandle? = nil
    ) {
      self.nodes = nodes
      self.fileContents = fileContents
      self.images = images
      self.imageFileHandle = imageFileHandle
      self.cancelFileHandle = cancelFileHandle
    }
  }

  public struct Status: Sendable {
    public let accountDetails: MegaAccountDetails
    public let storageState: MegaStorageState

    public init(
      accountDetails: MegaAccountDetails = MegaAccountDetails(
        storageUsed: 6_000_000_000,
        storageTotal: 20_000_000_000
      ),
      storageState: MegaStorageState = .green
    ) {
      self.accountDetails = accountDetails
      self.storageState = storageState
    }
  }

  public init(identity: Identity, contents: Contents, status: Status = Status()) {
    self.cancelFileHandle = contents.cancelFileHandle
    self.imageFileHandle = contents.imageFileHandle
    self.accountDetails = status.accountDetails
    self.storageState = status.storageState
    self.account = identity.account
    self.rootHandle = identity.rootHandle
    self.rubbishNode = identity.rubbishNode
    self.folderHandle = identity.folderHandle
    self.fileHandle = identity.fileHandle
    self.nodes = contents.nodes
    self.fileContents = contents.fileContents
    self.images = contents.images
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
    identity: .init(
      account: MegaAccount(
        userHandle: MegaHandle(0x7cb8_5f91_3ebc_029f), email: "kudos-tutu-shady@duck.com"),
      rootHandle: MegaHandle(0x9114_9535_2093),
      rubbishNode: folder(
        handle: 0x1bb2_8425_a6a2, parent: nil, name: "Rubbish Bin",
        created: 1_792_074_050),
      folderHandle: MegaHandle(0x99b4_8940_3c57),
      fileHandle: MegaHandle(0x53b2_c176_ee42)
    ),
    contents: .init(
      nodes: [
        folder(
          handle: 0x9114_9535_2093, parent: nil, name: "Cloud Drive",
          created: 1_792_074_050),
        folder(
          handle: 0x99b4_8940_3c57, parent: 0x9114_9535_2093, name: "Documents",
          created: 1_792_118_607),
        folder(
          handle: 0xd130_c030_3eb2, parent: 0x9114_9535_2093, name: "Empty Folder",
          created: 1_792_118_607),
        folder(
          handle: 0x9898_d164_a802, parent: 0x9114_9535_2093, name: "Names With Spaces & Ünicode",
          created: 1_792_118_607),
        folder(
          handle: 0x4036_0970_acb3, parent: 0x9114_9535_2093, name: "Photos",
          created: 1_792_118_607),
        folder(
          handle: 0x999a_0c10_ae16, parent: 0x9114_9535_2093, name: "Videos",
          created: 1_792_118_607),
        folder(
          handle: 0x8b3c_d962_3aa7, parent: 0x99b4_8940_3c57, name: "Projects",
          created: 1_792_118_607),
        folder(
          handle: 0x9b3a_0806_3a33, parent: 0x99b4_8940_3c57, name: "Reports",
          created: 1_792_118_607),
        file(
          handle: 0x53b2_c176_ee42, parent: 0x99b4_8940_3c57, name: "budget.csv", size: 76,
          created: 1_792_118_608, modified: 1_792_118_555,
          fingerprint: "DAUw3oQ-fDOaGB1LBGHD3fPK1QQbj9Fq"),
        file(
          handle: 0x1a3a_8c60_aaf3, parent: 0x99b4_8940_3c57, name: "versioned.txt", size: 57,
          created: 1_792_118_654, modified: 1_792_118_654,
          fingerprint: "DATk1eouThUyRCn-saI53UpymAR-j9Fq"),
        file(
          handle: 0x4838_9832_ae43, parent: 0x999a_0c10_ae16,
          name: "large-test-pattern.mp4", size: 602_422_957,
          created: 1_792_118_647, modified: 1_792_118_566,
          fingerprint: "HBK0-6CMb_NoIc8T1URi4eqp_3urWQQmj9Fq"),
      ],
      fileContents: [
        MegaHandle(0x53b2_c176_ee42): MegaFixtureContent.budgetCSV
      ],
      images: [
        MegaHandle(0x4838_9832_ae43): MegaFileImages(
          preview: MegaFixtureContent.preview,
          thumbnail: MegaFixtureContent.thumbnail
        )
      ],
      imageFileHandle: MegaHandle(0x4838_9832_ae43),
      cancelFileHandle: MegaHandle(0x4838_9832_ae43)
    )
  )

  /// The second account's Cloud Drive root and its `Shared Read-only` folder,
  /// read from `kumo-test-mega-2`.
  public static let secondAccount = MegaFixture(
    identity: .init(
      account: MegaAccount(
        userHandle: MegaHandle(0x3d04_3788_539b_dad7), email: "swore-dweeb-thrash@duck.com"),
      rootHandle: MegaHandle(0x990e_0965_3a1c),
      rubbishNode: folder(
        handle: 0x8a82_8c01_fc29, parent: nil, name: "Rubbish Bin",
        created: 1_792_118_019),
      folderHandle: MegaHandle(0x4092_cc15_ec89),
      fileHandle: MegaHandle(0x49ba_4167_2e0c)
    ),
    contents: .init(
      nodes: [
        folder(
          handle: 0x990e_0965_3a1c, parent: nil, name: "Cloud Drive",
          created: 1_792_118_019),
        folder(
          handle: 0x93bc_0117_fe58, parent: 0x990e_0965_3a1c, name: "Shared Full access",
          created: 1_792_118_701),
        folder(
          handle: 0x4092_cc15_ec89, parent: 0x990e_0965_3a1c, name: "Shared Read-only",
          created: 1_792_118_695),
        folder(
          handle: 0x931a_5067_a8a9, parent: 0x990e_0965_3a1c, name: "Shared Read-write",
          created: 1_792_118_697),
        folder(
          handle: 0xc810_0565_e8c9, parent: 0x4092_cc15_ec89, name: "Nested",
          created: 1_792_118_696),
        file(
          handle: 0x49ba_4167_2e0c, parent: 0x4092_cc15_ec89, name: "budget.csv", size: 76,
          created: 1_792_118_696, modified: 1_792_118_555,
          fingerprint: "DAUw3oQ-fDOaGB1LBGHD3fPK1QQbj9Fq"),
      ],
      fileContents: [
        MegaHandle(0x49ba_4167_2e0c): MegaFixtureContent.budgetCSV
      ]
    )
  )

  public static let all = [firstAccount, secondAccount]

  /// The bytes the test accounts hold, where a scenario compares a downloaded
  /// file's content or an image's shape. `/Documents/budget.csv` is the same file
  /// in both accounts (its MEGA fingerprint matches), so one value serves both
  /// fixtures.
  public enum MegaFixtureContent {
    /// `/Documents/budget.csv`, read from the test account on 2026-10-30.
    public static let budgetCSV = Data(
      ("month,income,expenses\n"
        + "2026-01,4200,3100\n"
        + "2026-02,4300,2900\n"
        + "2026-03,4100,3500\n").utf8
    )

    /// The preview the fake serves for the 602 MB video, in place of MEGA's. It
    /// starts with JPEG's marker and ends with the SDK's padding, so a caller
    /// that keeps or trims bytes is visible (`docs/research/mega-thumbnails.md`).
    public static let preview: Data = {
      var data = Data([0xFF, 0xD8, 0xFF, 0xE0])
      data.append(Data("kumo-preview".utf8))
      data.append(Data(repeating: 0, count: 5))
      return data
    }()

    /// The thumbnail the fake serves for the same video, distinct from its
    /// preview so a test can tell which one Kumo returned.
    public static let thumbnail: Data = {
      var data = Data([0xFF, 0xD8, 0xFF, 0xE0])
      data.append(Data("kumo-thumbnail".utf8))
      data.append(Data(repeating: 0, count: 3))
      return data
    }()
  }

  private static func folder(
    handle: UInt64,
    parent: UInt64?,
    name: String,
    created: TimeInterval
  ) -> MegaNode {
    MegaNode(
      handle: MegaHandle(handle),
      parent: parent.map { MegaHandle($0) },
      name: name,
      kind: .folder,
      size: nil,
      creationDate: Date(timeIntervalSince1970: created),
      modificationDate: nil,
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
