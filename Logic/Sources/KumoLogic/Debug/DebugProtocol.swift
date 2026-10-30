#if KUMO_DEBUG
  import Foundation

  /// The debug socket's typed request. Its password travels in the frame and is
  /// never written to a log; `description` redacts it.
  public enum DebugRequest: Sendable, Equatable {
    case signIn(id: UUID, email: String, password: String)
    case driveStates(id: UUID)
    case waitUntilStable(id: UUID, account: String, timeout: TimeInterval)
    case readRow(id: UUID, account: String, path: String)
    /// Finder's Remove Download, so a live test can evict without a sandboxed
    /// app's domain access.
    case evictItem(id: UUID, account: String, path: String)
  }

  extension DebugRequest: CustomStringConvertible, CustomDebugStringConvertible {
    /// Safe for logs: a command name and its request id only.
    public var commandName: String {
      switch self {
      case .signIn: return "signIn"
      case .driveStates: return "driveStates"
      case .waitUntilStable: return "waitUntilStable"
      case .readRow: return "readRow"
      case .evictItem: return "evictItem"
      }
    }

    public var requestID: UUID {
      switch self {
      case .signIn(let id, _, _),
        .driveStates(let id),
        .waitUntilStable(let id, _, _),
        .readRow(let id, _, _),
        .evictItem(let id, _, _):
        return id
      }
    }

    public var description: String {
      switch self {
      case .signIn(let id, let email, _):
        return "signIn(id: \(id.uuidString), email: \(email), password: <redacted>)"
      case .driveStates(let id):
        return "driveStates(id: \(id.uuidString))"
      case .waitUntilStable(let id, let account, let timeout):
        return "waitUntilStable(id: \(id.uuidString), account: \(account), timeout: \(timeout))"
      case .readRow(let id, let account, let path):
        return "readRow(id: \(id.uuidString), account: \(account), path: \(path))"
      case .evictItem(let id, let account, let path):
        return "evictItem(id: \(id.uuidString), account: \(account), path: \(path))"
      }
    }

    public var debugDescription: String { description }
  }

  public enum DebugSignInPath: String, Codable, Sendable, Equatable {
    /// The Account was not in the registry and a password signed it in.
    case signedIn
    /// The Account was already in the registry and its Session resumed it.
    case resumed
  }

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

    public init(
      identifier: String,
      handle: String,
      parent: String?,
      name: String,
      kind: String,
      size: Int64?,
      creationDate: Date,
      modificationDate: Date?,
      fingerprint: String?
    ) {
      self.identifier = identifier
      self.handle = handle
      self.parent = parent
      self.name = name
      self.kind = kind
      self.size = size
      self.creationDate = creationDate
      self.modificationDate = modificationDate
      self.fingerprint = fingerprint
    }
  }

  extension DebugRow {
    public init(_ item: StoredItem) {
      self.init(
        identifier: item.identifier.hex,
        handle: item.handle.hex,
        parent: item.parent?.hex,
        name: item.name,
        kind: item.kind == .folder ? "folder" : "file",
        size: item.size,
        creationDate: item.creationDate,
        modificationDate: item.modificationDate,
        fingerprint: item.fingerprint
      )
    }
  }

  public enum DebugAnswer: Sendable, Equatable {
    case signedIn(id: UUID, email: String, path: DebugSignInPath)
    case driveStates(id: UUID, drives: [DebugDriveState])
    /// The system answered `waitForStabilization`; `elapsed` is its duration.
    case stable(id: UUID, elapsed: TimeInterval)
    case row(id: UUID, row: DebugRow)
    case evicted(id: UUID)
    case failure(id: UUID, reason: String)
  }

  /// Every request carries the per-run token the app read before it started
  /// listening. The app checks it before dispatching anything.
  public struct DebugRequestEnvelope: Codable, Sendable, Equatable {
    public let token: String
    public let request: DebugRequest

    public init(token: String, request: DebugRequest) {
      self.token = token
      self.request = request
    }
  }

  public enum DebugMessage: Sendable, Equatable {
    case request(DebugRequestEnvelope)
    case answer(DebugAnswer)
  }

  extension DebugRequest: Codable {
    private enum CodingKeys: String, CodingKey {
      case kind
      case id
      case email
      case password
      case account
      case timeout
      case path
    }

    private enum Kind: String, Codable {
      case signIn
      case driveStates
      case waitUntilStable
      case readRow
      case evictItem
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let id = try container.decode(UUID.self, forKey: .id)
      switch try container.decode(Kind.self, forKey: .kind) {
      case .signIn:
        self = .signIn(
          id: id,
          email: try container.decode(String.self, forKey: .email),
          password: try container.decode(String.self, forKey: .password)
        )
      case .driveStates:
        self = .driveStates(id: id)
      case .waitUntilStable:
        self = .waitUntilStable(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          timeout: try container.decode(TimeInterval.self, forKey: .timeout)
        )
      case .readRow:
        self = .readRow(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          path: try container.decode(String.self, forKey: .path)
        )
      case .evictItem:
        self = .evictItem(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          path: try container.decode(String.self, forKey: .path)
        )
      }
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .signIn(let id, let email, let password):
        try container.encode(Kind.signIn, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(email, forKey: .email)
        try container.encode(password, forKey: .password)
      case .driveStates(let id):
        try container.encode(Kind.driveStates, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .waitUntilStable(let id, let account, let timeout):
        try container.encode(Kind.waitUntilStable, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(timeout, forKey: .timeout)
      case .readRow(let id, let account, let path):
        try container.encode(Kind.readRow, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(path, forKey: .path)
      case .evictItem(let id, let account, let path):
        try container.encode(Kind.evictItem, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(path, forKey: .path)
      }
    }
  }

  extension DebugAnswer: Codable {
    private enum CodingKeys: String, CodingKey {
      case kind
      case id
      case email
      case path
      case drives
      case elapsed
      case row
      case reason
    }

    private enum Kind: String, Codable {
      case signedIn
      case driveStates
      case stable
      case row
      case evicted
      case failure
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let id = try container.decode(UUID.self, forKey: .id)
      switch try container.decode(Kind.self, forKey: .kind) {
      case .signedIn:
        self = .signedIn(
          id: id,
          email: try container.decode(String.self, forKey: .email),
          path: try container.decode(DebugSignInPath.self, forKey: .path)
        )
      case .driveStates:
        self = .driveStates(
          id: id,
          drives: try container.decode([DebugDriveState].self, forKey: .drives)
        )
      case .stable:
        self = .stable(id: id, elapsed: try container.decode(TimeInterval.self, forKey: .elapsed))
      case .row:
        self = .row(id: id, row: try container.decode(DebugRow.self, forKey: .row))
      case .evicted:
        self = .evicted(id: id)
      case .failure:
        self = .failure(
          id: id,
          reason: try container.decode(String.self, forKey: .reason)
        )
      }
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .signedIn(let id, let email, let path):
        try container.encode(Kind.signedIn, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(email, forKey: .email)
        try container.encode(path, forKey: .path)
      case .driveStates(let id, let drives):
        try container.encode(Kind.driveStates, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(drives, forKey: .drives)
      case .stable(let id, let elapsed):
        try container.encode(Kind.stable, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(elapsed, forKey: .elapsed)
      case .row(let id, let row):
        try container.encode(Kind.row, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(row, forKey: .row)
      case .evicted(let id):
        try container.encode(Kind.evicted, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .failure(let id, let reason):
        try container.encode(Kind.failure, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(reason, forKey: .reason)
      }
    }
  }

  extension DebugMessage: Codable {
    private enum CodingKeys: String, CodingKey {
      case request
      case answer
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      if container.contains(.request) {
        self = .request(try container.decode(DebugRequestEnvelope.self, forKey: .request))
      } else if container.contains(.answer) {
        self = .answer(try container.decode(DebugAnswer.self, forKey: .answer))
      } else {
        throw DecodingError.dataCorrupted(
          DecodingError.Context(
            codingPath: decoder.codingPath,
            debugDescription: "DebugMessage needs a request or answer key"
          )
        )
      }
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .request(let value):
        try container.encode(value, forKey: .request)
      case .answer(let value):
        try container.encode(value, forKey: .answer)
      }
    }
  }

  /// The live runner's client. The timeout covers the whole exchange, so the
  /// caller sets it longer than the request's own deadline.
  public struct DebugSocketClient: Sendable {
    public let path: URL
    public let token: String
    public let timeout: TimeInterval

    public init(path: URL, token: String, timeout: TimeInterval = 30) {
      self.path = path
      self.token = token
      self.timeout = timeout
    }

    public func send(_ request: DebugRequest) throws -> DebugAnswer {
      let reply = try UnixSocketClient<DebugMessage>(path: path, timeout: timeout).exchange(
        .request(DebugRequestEnvelope(token: token, request: request)),
        isAnswer: { message in
          if case .answer = message { true } else { false }
        }
      )
      guard case .answer(let answer) = reply else {
        throw UnixSocketError.unexpectedMessage
      }
      return answer
    }
  }
#endif
