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
    /// Runs one catch-up through the wake and network path, timeout included.
    case forceCatchUp(id: UUID, account: String)
    /// Re-reads the whole tree and reconciles the store, as a server-forced
    /// reload does.
    case forceReload(id: UUID, account: String)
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
      case .forceCatchUp: return "forceCatchUp"
      case .forceReload: return "forceReload"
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
        .forceCatchUp(let id, _),
        .forceReload(let id, _):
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
      case .forceCatchUp(let id, let account):
        return "forceCatchUp(id: \(id.uuidString), account: \(account))"
      case .forceReload(let id, let account):
        return "forceReload(id: \(id.uuidString), account: \(account))"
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
    case caughtUp(id: UUID)
    case reloaded(id: UUID)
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
      case holdWorkingSetSignal
      case releaseWorkingSetSignal
      case forceCatchUp
      case forceReload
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
      case .forceCatchUp:
        self = .forceCatchUp(
          id: id,
          account: try container.decode(String.self, forKey: .account)
        )
      case .forceReload:
        self = .forceReload(
          id: id,
          account: try container.decode(String.self, forKey: .account)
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
      case .forceCatchUp(let id, let account):
        try container.encode(Kind.forceCatchUp, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
      case .forceReload(let id, let account):
        try container.encode(Kind.forceReload, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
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
      case caughtUp
      case reloaded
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
      case .caughtUp:
        self = .caughtUp(id: id)
      case .reloaded:
        self = .reloaded(id: id)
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
      case .caughtUp(let id):
        try container.encode(Kind.caughtUp, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .reloaded(let id):
        try container.encode(Kind.reloaded, forKey: .kind)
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
#endif
