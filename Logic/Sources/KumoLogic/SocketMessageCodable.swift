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
  }

  private enum Kind: String, Codable {
    case appDescription
    case fetchContents
    case cancelFetch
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
    case .fetchContents:
      self = .fetchContents(
        id: id,
        domain: try container.decode(String.self, forKey: .domain),
        item: try container.decode(String.self, forKey: .item)
      )
    case .cancelFetch:
      self = .cancelFetch(
        id: id,
        domain: try container.decode(String.self, forKey: .domain),
        item: try container.decode(String.self, forKey: .item)
      )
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
    case .upload(
      let id, let domain, let item, let template, let parent, let name, let renames,
      let moves, let targetParent, let targetName, let kind, let path, let version):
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

extension SocketAnswer: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case id
    case text
    case path
    case handle
    case reason
    case item
    case items
    case images
    case code
    case fetchContent
  }

  private enum Kind: String, Codable {
    case appDescription
    case contents
    case cancelled
    case failure
    case thumbnails
    case creationBegun
    case reimported
    case uploaded
    case modified
    case deleted
    case collision
    case deletionRejected
    case uploadFailure
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let id = try container.decode(UUID.self, forKey: .id)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .appDescription:
      self = .appDescription(
        id: id,
        text: try container.decode(String.self, forKey: .text)
      )
    case .contents:
      self = .contents(
        id: id,
        path: try container.decode(String.self, forKey: .path),
        handle: try container.decode(String.self, forKey: .handle)
      )
    case .cancelled:
      self = .cancelled(id: id)
    case .failure:
      self = .failure(
        id: id,
        reason: try container.decode(String.self, forKey: .reason)
      )
    case .thumbnails:
      self = .thumbnails(
        id: id,
        images: try container.decode([SocketThumbnail].self, forKey: .images)
      )
    case .creationBegun:
      self = .creationBegun(
        id: id,
        item: try container.decode(String.self, forKey: .item)
      )
    case .reimported:
      self = .reimported(
        id: id,
        item: try container.decodeIfPresent(SocketItem.self, forKey: .item),
        fetchContent: try container.decodeIfPresent(Bool.self, forKey: .fetchContent) ?? false
      )
    case .uploaded:
      self = .uploaded(
        id: id,
        item: try container.decode(SocketItem.self, forKey: .item)
      )
    case .modified:
      self = .modified(
        id: id,
        item: try container.decode(SocketItem.self, forKey: .item)
      )
    case .deleted:
      self = .deleted(id: id)
    case .collision:
      self = .collision(
        id: id,
        item: try container.decode(SocketItem.self, forKey: .item)
      )
    case .deletionRejected:
      self = .deletionRejected(
        id: id,
        item: try container.decode(SocketItem.self, forKey: .item)
      )
    case .uploadFailure:
      self = .uploadFailure(
        id: id,
        reason: try container.decode(String.self, forKey: .reason),
        code: try container.decode(SocketUploadFailureCode.self, forKey: .code)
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
    case .contents(let id, let path, let handle):
      try container.encode(Kind.contents, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(path, forKey: .path)
      try container.encode(handle, forKey: .handle)
    case .cancelled(let id):
      try container.encode(Kind.cancelled, forKey: .kind)
      try container.encode(id, forKey: .id)
    case .failure(let id, let reason):
      try container.encode(Kind.failure, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(reason, forKey: .reason)
    case .thumbnails(let id, let images):
      try container.encode(Kind.thumbnails, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(images, forKey: .images)
    case .creationBegun(let id, let item):
      try container.encode(Kind.creationBegun, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(item, forKey: .item)
    case .reimported(let id, let item, let fetchContent):
      try container.encode(Kind.reimported, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encodeIfPresent(item, forKey: .item)
      try container.encode(fetchContent, forKey: .fetchContent)
    case .uploaded(let id, let item):
      try container.encode(Kind.uploaded, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(item, forKey: .item)
    case .modified(let id, let item):
      try container.encode(Kind.modified, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(item, forKey: .item)
    case .deleted(let id):
      try container.encode(Kind.deleted, forKey: .kind)
      try container.encode(id, forKey: .id)
    case .collision(let id, let item):
      try container.encode(Kind.collision, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(item, forKey: .item)
    case .deletionRejected(let id, let item):
      try container.encode(Kind.deletionRejected, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(item, forKey: .item)
    case .uploadFailure(let id, let reason, let code):
      try container.encode(Kind.uploadFailure, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(reason, forKey: .reason)
      try container.encode(code, forKey: .code)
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
