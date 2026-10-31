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
    /// A named stop point: keeps the Drive's working-set signal until the
    /// matching release, so a live test can put several changes in the store
    /// before fileproviderd enumerates them.
    case holdWorkingSetSignal(id: UUID, account: String)
    case releaseWorkingSetSignal(id: UUID, account: String)
    /// fileproviderd's user-visible URL for an item identifier. It answers
    /// without enumerating the item's folder, so a live test can read where the
    /// system placed an item before anything materializes it on disk.
    case visibleItem(id: UUID, account: String, item: String)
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
      case .holdWorkingSetSignal: return "holdWorkingSetSignal"
      case .releaseWorkingSetSignal: return "releaseWorkingSetSignal"
      case .visibleItem: return "visibleItem"
      }
    }

    public var requestID: UUID {
      switch self {
      case .signIn(let id, _, _),
        .driveStates(let id),
        .waitUntilStable(let id, _, _),
        .readRow(let id, _, _),
        .evictItem(let id, _, _),
        .holdWorkingSetSignal(let id, _),
        .releaseWorkingSetSignal(let id, _),
        .visibleItem(let id, _, _):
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
      case .holdWorkingSetSignal(let id, let account):
        return "holdWorkingSetSignal(id: \(id.uuidString), account: \(account))"
      case .releaseWorkingSetSignal(let id, let account):
        return "releaseWorkingSetSignal(id: \(id.uuidString), account: \(account))"
      case .visibleItem(let id, let account, let item):
        return "visibleItem(id: \(id.uuidString), account: \(account), item: \(item))"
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

  public enum DebugAnswer: Sendable, Equatable {
    case signedIn(id: UUID, email: String, path: DebugSignInPath)
    case driveStates(id: UUID, drives: [DebugDriveState])
    /// The system answered `waitForStabilization`; `elapsed` is its duration.
    case stable(id: UUID, elapsed: TimeInterval)
    case row(id: UUID, row: DebugRow)
    case evicted(id: UUID)
    case signalHeld(id: UUID)
    case signalReleased(id: UUID)
    case visibleItem(id: UUID, path: String)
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
      case item
    }

    private enum Kind: String, Codable {
      case signIn
      case driveStates
      case waitUntilStable
      case readRow
      case evictItem
      case holdWorkingSetSignal
      case releaseWorkingSetSignal
      case visibleItem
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
      case .holdWorkingSetSignal:
        self = .holdWorkingSetSignal(
          id: id,
          account: try container.decode(String.self, forKey: .account)
        )
      case .releaseWorkingSetSignal:
        self = .releaseWorkingSetSignal(
          id: id,
          account: try container.decode(String.self, forKey: .account)
        )
      case .visibleItem:
        self = .visibleItem(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          item: try container.decode(String.self, forKey: .item)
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
      case .holdWorkingSetSignal(let id, let account):
        try container.encode(Kind.holdWorkingSetSignal, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
      case .releaseWorkingSetSignal(let id, let account):
        try container.encode(Kind.releaseWorkingSetSignal, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
      case .visibleItem(let id, let account, let item):
        try container.encode(Kind.visibleItem, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(item, forKey: .item)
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
      case signalHeld
      case signalReleased
      case visibleItem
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
      case .signalHeld:
        self = .signalHeld(id: id)
      case .signalReleased:
        self = .signalReleased(id: id)
      case .visibleItem:
        self = .visibleItem(
          id: id,
          path: try container.decode(String.self, forKey: .path)
        )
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
      case .signalHeld(let id):
        try container.encode(Kind.signalHeld, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .signalReleased(let id):
        try container.encode(Kind.signalReleased, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .visibleItem(let id, let path):
        try container.encode(Kind.visibleItem, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(path, forKey: .path)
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
