#if KUMO_DEBUG
  import Foundation

  /// One Kumo Dev Drive as the app sees it. `finderPath` is the Drive's folder
  /// in `~/Library/CloudStorage/`, which the runner names when a Drive is off.
  public struct DebugDriveState: Codable, Sendable, Equatable {
    public let identifier: String
    public let displayName: String
    public let userEnabled: Bool
    public let finderPath: String?

    public init(
      identifier: String,
      displayName: String,
      userEnabled: Bool,
      finderPath: String?
    ) {
      self.identifier = identifier
      self.displayName = displayName
      self.userEnabled = userEnabled
      self.finderPath = finderPath
    }
  }

  /// Every column of an item-store row, as the live test compares it with
  /// `fileproviderctl evaluate`.
  public struct DebugRow: Codable, Sendable, Equatable {
    public let identifier: String
    public let handle: String
    public let parent: String?
    public let name: String
    public let kind: String
    public let size: Int64?
    public let creationDate: Date
    public let modificationDate: Date?
    public let fingerprint: String?
    /// True for a direct child of the Rubbish Bin.
    public let inTrash: Bool
    /// The Account-wide change sequence of the row's last change.
    public let sequence: UInt64

    public struct Identity: Sendable {
      public let identifier: String
      public let handle: String
      public let parent: String?
      public let name: String

      public init(identifier: String, handle: String, parent: String?, name: String) {
        self.identifier = identifier
        self.handle = handle
        self.parent = parent
        self.name = name
      }
    }

    public struct Details: Sendable {
      public let kind: String
      public let size: Int64?
      public let creationDate: Date
      public let modificationDate: Date?
      public let fingerprint: String?
      public let inTrash: Bool
      public let sequence: UInt64

      public init(
        kind: String,
        size: Int64?,
        creationDate: Date,
        modificationDate: Date?,
        fingerprint: String?,
        inTrash: Bool = false,
        sequence: UInt64
      ) {
        self.kind = kind
        self.size = size
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.fingerprint = fingerprint
        self.inTrash = inTrash
        self.sequence = sequence
      }
    }

    public init(identity: Identity, details: Details) {
      self.identifier = identity.identifier
      self.handle = identity.handle
      self.parent = identity.parent
      self.name = identity.name
      self.kind = details.kind
      self.size = details.size
      self.creationDate = details.creationDate
      self.modificationDate = details.modificationDate
      self.fingerprint = details.fingerprint
      self.inTrash = details.inTrash
      self.sequence = details.sequence
    }
  }

  extension DebugRow {
    public init(_ item: StoredItem) {
      self.init(
        identity: Identity(
          identifier: item.identifier.hex,
          handle: item.handle.hex,
          parent: item.parent?.hex,
          name: item.name
        ),
        details: Details(
          kind: item.kind == .folder ? "folder" : "file",
          size: item.size,
          creationDate: item.creationDate,
          modificationDate: item.modificationDate,
          fingerprint: item.fingerprint,
          inTrash: item.inTrash,
          sequence: item.sequence
        )
      )
    }
  }

#endif
