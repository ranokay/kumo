import Foundation

/// The extension's app-group socket uses one `SocketMessage` type for requests,
/// progress and answers.
public typealias ExtensionSocketServer = UnixSocketServer<SocketMessage>
public typealias ExtensionSocketClient = UnixSocketClient<SocketMessage>

/// A message the extension sends to the app.
public enum SocketRequest: Sendable, Equatable {
  /// The debug Drive asks the app to describe itself.
  case appDescription(id: UUID)
}

/// Work the app reports before it answers.
public enum SocketProgress: Sendable, Equatable {
  case started(id: UUID)
}

/// The app's answer to a request.
public enum SocketAnswer: Sendable, Equatable {
  case appDescription(id: UUID, text: String)
  case failure(id: UUID, reason: String)
}

/// One frame on the socket: `{"request": {...}}`, `{"progress": {...}}` or
/// `{"answer": {...}}`, with a `kind` discriminator inside.
public enum SocketMessage: Sendable, Equatable {
  case request(SocketRequest)
  case progress(SocketProgress)
  case answer(SocketAnswer)
}

public enum SocketFrameError: Error, Equatable {
  case oversizedFrame(Int)
  case malformedFrame
}

extension SocketRequest: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case id
  }

  private enum Kind: String, Codable {
    case appDescription
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .appDescription:
      self = .appDescription(id: try container.decode(UUID.self, forKey: .id))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .appDescription(let id):
      try container.encode(Kind.appDescription, forKey: .kind)
      try container.encode(id, forKey: .id)
    }
  }
}

extension SocketProgress: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case id
  }

  private enum Kind: String, Codable {
    case started
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .started:
      self = .started(id: try container.decode(UUID.self, forKey: .id))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .started(let id):
      try container.encode(Kind.started, forKey: .kind)
      try container.encode(id, forKey: .id)
    }
  }
}

extension SocketAnswer: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case id
    case text
    case reason
  }

  private enum Kind: String, Codable {
    case appDescription
    case failure
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .appDescription:
      self = .appDescription(
        id: try container.decode(UUID.self, forKey: .id),
        text: try container.decode(String.self, forKey: .text)
      )
    case .failure:
      self = .failure(
        id: try container.decode(UUID.self, forKey: .id),
        reason: try container.decode(String.self, forKey: .reason)
      )
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .appDescription(let id, let text):
      try container.encode(Kind.appDescription, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(text, forKey: .text)
    case .failure(let id, let reason):
      try container.encode(Kind.failure, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(reason, forKey: .reason)
    }
  }
}

extension SocketMessage: Codable {
  private enum CodingKeys: String, CodingKey {
    case request
    case progress
    case answer
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if container.contains(.request) {
      self = .request(try container.decode(SocketRequest.self, forKey: .request))
    } else if container.contains(.progress) {
      self = .progress(try container.decode(SocketProgress.self, forKey: .progress))
    } else if container.contains(.answer) {
      self = .answer(try container.decode(SocketAnswer.self, forKey: .answer))
    } else {
      throw DecodingError.dataCorrupted(
        DecodingError.Context(
          codingPath: decoder.codingPath,
          debugDescription: "SocketMessage needs a request, progress or answer key"
        )
      )
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .request(let value):
      try container.encode(value, forKey: .request)
    case .progress(let value):
      try container.encode(value, forKey: .progress)
    case .answer(let value):
      try container.encode(value, forKey: .answer)
    }
  }
}

/// Length-prefixed JSON frames: a 4-byte big-endian length, then the body.
public enum SocketFrame<Message: Codable> {
  public static var maximumLength: Int { 1 << 20 }

  public static func encode(_ message: Message) throws -> Data {
    let body = try JSONEncoder().encode(message)
    guard body.count <= maximumLength else {
      throw SocketFrameError.oversizedFrame(body.count)
    }
    let length = UInt32(body.count)
    var frame = Data([
      UInt8((length >> 24) & 0xFF),
      UInt8((length >> 16) & 0xFF),
      UInt8((length >> 8) & 0xFF),
      UInt8(length & 0xFF),
    ])
    frame.append(body)
    return frame
  }

  /// Decodes one frame from the front of `buffer`. Returns `nil` and consumes
  /// nothing while the frame is incomplete.
  public static func decode(from buffer: inout Data) throws -> Message? {
    guard buffer.count >= 4 else { return nil }
    let length = buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
    guard length <= maximumLength else {
      throw SocketFrameError.oversizedFrame(length)
    }
    guard buffer.count >= 4 + length else { return nil }
    let body = buffer.subdata(in: 4..<(4 + length))
    buffer.removeSubrange(0..<(4 + length))
    do {
      return try JSONDecoder().decode(Message.self, from: body)
    } catch {
      throw SocketFrameError.malformedFrame
    }
  }
}
