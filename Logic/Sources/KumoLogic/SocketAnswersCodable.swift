import Foundation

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
    case offset
    case length
  }

  private enum Kind: String, Codable {
    case appDescription
    case contents
    case partialContents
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
    case .partialContents:
      self = .partialContents(
        id: id,
        path: try container.decode(String.self, forKey: .path),
        offset: try container.decode(Int64.self, forKey: .offset),
        length: try container.decode(Int64.self, forKey: .length),
        handle: try container.decode(String.self, forKey: .handle)
      )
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
    case .partialContents(let id, let path, let offset, let length, let handle):
      try container.encode(Kind.partialContents, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encode(path, forKey: .path)
      try container.encode(offset, forKey: .offset)
      try container.encode(length, forKey: .length)
      try container.encode(handle, forKey: .handle)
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
