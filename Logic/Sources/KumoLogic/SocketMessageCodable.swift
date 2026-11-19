import Foundation

// The socket's wire format: one JSON shape per message kind.
extension SocketRequest: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case id
    case domain
    case item
    case items
    case template
    case parent
    case name
    case renames
    case moves
    case targetParent
    case targetName
    case itemKind
    case path
    case recursive
    case version
    case deletionConflicted
    case inTrash
    case offset
    case length
    case alignment
  }

  private enum Kind: String, Codable {
    case appDescription
    case fetchContents
    case cancelFetch
    case fetchPartialContents
    case cancelPartialContents
    case fetchThumbnails
    case cancelThumbnails
    case beginCreation
    case reimport
    case upload
    case modify
    case delete
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let id = try container.decode(UUID.self, forKey: .id)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .appDescription:
      self = .appDescription(id: id)
    case .fetchContents, .cancelFetch, .fetchPartialContents, .cancelPartialContents:
      self = try Self.contentsRequest(
        try container.decode(Kind.self, forKey: .kind), from: container, id: id)
    case .fetchThumbnails:
      self = .fetchThumbnails(
        id: id,
        domain: try container.decode(String.self, forKey: .domain),
        items: try container.decode([String].self, forKey: .items)
      )
    case .cancelThumbnails:
      self = .cancelThumbnails(
        id: id,
        domain: try container.decode(String.self, forKey: .domain)
      )
    case .beginCreation:
      self = .beginCreation(
        id: id,
        domain: try container.decode(String.self, forKey: .domain),
        template: try container.decode(String.self, forKey: .template),
        parent: try container.decodeIfPresent(String.self, forKey: .parent),
        name: try container.decode(String.self, forKey: .name),
        kind: try container.decode(String.self, forKey: .itemKind),
        deletionConflicted: try container.decodeIfPresent(
          Bool.self, forKey: .deletionConflicted) ?? false
      )
    case .reimport:
      self = try Self.reimport(from: container, id: id)
    case .upload:
      let parent = try container.decodeIfPresent(String.self, forKey: .parent)
      let name = try container.decode(String.self, forKey: .name)
      self = .upload(
        id: id,
        domain: try container.decode(String.self, forKey: .domain),
        item: try container.decode(String.self, forKey: .item),
        template: try container.decodeIfPresent(String.self, forKey: .template),
        parent: parent,
        name: name,
        renames: try container.decodeIfPresent(Bool.self, forKey: .renames) ?? true,
        moves: try container.decodeIfPresent(Bool.self, forKey: .moves) ?? true,
        targetParent: try container.contains(.targetParent)
          ? container.decodeIfPresent(String.self, forKey: .targetParent)
          : parent,
        targetName: try container.decodeIfPresent(String.self, forKey: .targetName)
          ?? name,
        kind: try container.decode(String.self, forKey: .itemKind),
        path: try container.decodeIfPresent(String.self, forKey: .path),
        version: try container.decodeIfPresent(SocketItemVersion.self, forKey: .version)
      )
    case .modify:
      self = .modify(
        id: id,
        domain: try container.decode(String.self, forKey: .domain),
        item: try container.decode(String.self, forKey: .item),
        parent: try container.decodeIfPresent(String.self, forKey: .parent),
        name: try container.decode(String.self, forKey: .name)
      )
    case .delete:
      self = .delete(
        id: id,
        domain: try container.decode(String.self, forKey: .domain),
        item: try container.decode(String.self, forKey: .item),
        recursive: try container.decode(Bool.self, forKey: .recursive),
        version: try container.decodeIfPresent(SocketItemVersion.self, forKey: .version)
      )
    }
  }

  /// The fetch and cancel requests, which share their domain and item fields.
  private static func contentsRequest(
    _ kind: Kind,
    from container: KeyedDecodingContainer<CodingKeys>,
    id: UUID
  ) throws -> SocketRequest {
    let domain = try container.decode(String.self, forKey: .domain)
    let item = try container.decode(String.self, forKey: .item)
    switch kind {
    case .fetchContents:
      return .fetchContents(id: id, domain: domain, item: item)
    case .cancelFetch:
      return .cancelFetch(id: id, domain: domain, item: item)
    case .fetchPartialContents:
      return .fetchPartialContents(
        id: id,
        domain: domain,
        item: item,
        offset: try container.decode(Int64.self, forKey: .offset),
        length: try container.decode(Int64.self, forKey: .length),
        alignment: try container.decode(Int64.self, forKey: .alignment)
      )
    default:
      return .cancelPartialContents(id: id, domain: domain, item: item)
    }
  }

  /// The re-import's fields, kept out of the switch so its body stays readable.
  private static func reimport(
    from container: KeyedDecodingContainer<CodingKeys>,
    id: UUID
  ) throws -> SocketRequest {
    SocketRequest.reimport(
      id: id,
      domain: try container.decode(String.self, forKey: .domain),
      parent: try container.decodeIfPresent(String.self, forKey: .parent),
      name: try container.decode(String.self, forKey: .name),
      kind: try container.decode(String.self, forKey: .itemKind),
      path: try container.decodeIfPresent(String.self, forKey: .path),
      inTrash: try container.decodeIfPresent(Bool.self, forKey: .inTrash) ?? false
    )
  }

  private static func encodeUpload(
    _ request: SocketRequest,
    into container: inout KeyedEncodingContainer<CodingKeys>
  ) throws {
    guard
      case .upload(
        let id, let domain, let item, let template, let parent, let name, let renames,
        let moves, let targetParent, let targetName, let kind, let path, let version) = request
    else {
      return
    }
    try container.encode(Kind.upload, forKey: .kind)
    try container.encode(id, forKey: .id)
    try container.encode(domain, forKey: .domain)
    try container.encode(item, forKey: .item)
    try container.encodeIfPresent(template, forKey: .template)
    try container.encodeIfPresent(parent, forKey: .parent)
    try container.encode(name, forKey: .name)
    try container.encode(renames, forKey: .renames)
    try container.encode(moves, forKey: .moves)
    try container.encode(targetParent, forKey: .targetParent)
    try container.encode(targetName, forKey: .targetName)
    try container.encode(kind, forKey: .itemKind)
    try container.encodeIfPresent(path, forKey: .path)
    try container.encodeIfPresent(version, forKey: .version)
  }

  private static func encodePartial(
    id: UUID,
    domain: String,
    item: String,
    offset: Int64,
    length: Int64,
    alignment: Int64,
    into container: inout KeyedEncodingContainer<CodingKeys>
  ) throws {
    try container.encode(Kind.fetchPartialContents, forKey: .kind)
    try container.encode(id, forKey: .id)
    try container.encode(domain, forKey: .domain)
    try container.encode(item, forKey: .item)
    try container.encode(offset, forKey: .offset)
    try container.encode(length, forKey: .length)
    try container.encode(alignment, forKey: .alignment)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .appDescription(let id):
      try container.encode(Kind.appDescription, forKey: .kind)
      try container.encode(id, forKey: .id)
    case .fetchContents(let id, let domain, let item):
      try container.encode(Kind.fetchContents, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(domain, forKey: .domain)
      try container.encode(item, forKey: .item)
    case .cancelFetch(let id, let domain, let item):
      try container.encode(Kind.cancelFetch, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(domain, forKey: .domain)
      try container.encode(item, forKey: .item)
    case .fetchPartialContents(let id, let domain, let item, let offset, let length, let alignment):
      try Self.encodePartial(
        id: id, domain: domain, item: item, offset: offset, length: length,
        alignment: alignment, into: &container)
    case .cancelPartialContents(let id, let domain, let item):
      try container.encode(Kind.cancelPartialContents, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(domain, forKey: .domain)
      try container.encode(item, forKey: .item)
    case .fetchThumbnails(let id, let domain, let items):
      try container.encode(Kind.fetchThumbnails, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(domain, forKey: .domain)
      try container.encode(items, forKey: .items)
    case .cancelThumbnails(let id, let domain):
      try container.encode(Kind.cancelThumbnails, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(domain, forKey: .domain)
    case .beginCreation(
      let id, let domain, let template, let parent, let name, let kind,
      let deletionConflicted):
      try container.encode(Kind.beginCreation, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(domain, forKey: .domain)
      try container.encode(template, forKey: .template)
      try container.encodeIfPresent(parent, forKey: .parent)
      try container.encode(name, forKey: .name)
      try container.encode(kind, forKey: .itemKind)
      try container.encode(deletionConflicted, forKey: .deletionConflicted)
    case .reimport(let id, let domain, let parent, let name, let kind, let path, let inTrash):
      try container.encode(Kind.reimport, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(domain, forKey: .domain)
      try container.encodeIfPresent(parent, forKey: .parent)
      try container.encode(name, forKey: .name)
      try container.encode(kind, forKey: .itemKind)
      try container.encodeIfPresent(path, forKey: .path)
      try container.encode(inTrash, forKey: .inTrash)
    case .upload:
      try Self.encodeUpload(self, into: &container)
    case .modify(let id, let domain, let item, let parent, let name):
      try container.encode(Kind.modify, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(domain, forKey: .domain)
      try container.encode(item, forKey: .item)
      try container.encodeIfPresent(parent, forKey: .parent)
      try container.encode(name, forKey: .name)
    case .delete(let id, let domain, let item, let recursive, let version):
      try container.encode(Kind.delete, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(domain, forKey: .domain)
      try container.encode(item, forKey: .item)
      try container.encode(recursive, forKey: .recursive)
      try container.encodeIfPresent(version, forKey: .version)
    }
  }
}

extension SocketProgress: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case id
    case transferred
    case total
  }

  private enum Kind: String, Codable {
    case started
    case download
    case upload
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let id = try container.decode(UUID.self, forKey: .id)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .started:
      self = .started(id: id)
    case .download:
      self = .download(
        id: id,
        transferred: try container.decode(Int64.self, forKey: .transferred),
        total: try container.decode(Int64.self, forKey: .total)
      )
    case .upload:
      self = .upload(
        id: id,
        transferred: try container.decode(Int64.self, forKey: .transferred),
        total: try container.decode(Int64.self, forKey: .total)
      )
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .started(let id):
      try container.encode(Kind.started, forKey: .kind)
      try container.encode(id, forKey: .id)
    case .download(let id, let transferred, let total):
      try container.encode(Kind.download, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(transferred, forKey: .transferred)
      try container.encode(total, forKey: .total)
    case .upload(let id, let transferred, let total):
      try container.encode(Kind.upload, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(transferred, forKey: .transferred)
      try container.encode(total, forKey: .total)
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
