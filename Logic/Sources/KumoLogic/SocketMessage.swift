import Foundation

/// The extension's app-group socket uses one `SocketMessage` type for requests,
/// progress and answers.
public typealias ExtensionSocketServer = UnixSocketServer<SocketMessage>
public typealias ExtensionSocketClient = UnixSocketClient<SocketMessage>

/// A message the extension sends to the app.
public enum SocketRequest: Sendable, Equatable {
  /// The debug Drive asks the app to describe itself.
  case appDescription(id: UUID)
  /// The extension asks the app to download a file. The app writes it into its
  /// download staging folder and answers with the staged path.
  case fetchContents(id: UUID, domain: String, item: String)
  /// The system cancelled the call `id`; the app cancels its download.
  case cancelFetch(id: UUID, domain: String, item: String)
  /// The system asks for part of a file. The app answers from a read-ahead
  /// with a clone of the streamed cache and the range to take from it
  /// (ADR-0018).
  case fetchPartialContents(
    id: UUID,
    domain: String,
    item: String,
    offset: Int64,
    length: Int64,
    alignment: Int64
  )
  /// The system cancelled the partial call `id`; its read-ahead stops and
  /// lands.
  case cancelPartialContents(id: UUID, domain: String, item: String)
  /// The extension asks the app for one image per item, as Finder's
  /// `fetchThumbnails` call named them. The app fetches them together and
  /// answers with MEGA's bytes, or with no image for a file MEGA has none for
  /// (ADR-0017).
  case fetchThumbnails(id: UUID, domain: String, items: [String])
  /// The system cancelled the thumbnail call `id`; the app drops its fetches.
  case cancelThumbnails(id: UUID, domain: String)
  /// The extension asks the app to record a creation and return the item
  /// identifier the call must use. A replay with the same template identifier
  /// gets the identifier recorded before a crash (ADR-0003). A
  /// `.deletionConflicted` creation carries the deleted item's identifier in
  /// its template and may name folders MEGA deleted too (ADR-0005, CONF-7).
  case beginCreation(
    id: UUID,
    domain: String,
    template: String,
    parent: String?,
    name: String,
    kind: String,
    deletionConflicted: Bool
  )
  /// The system is re-offering an item that is on disk after the Account's item
  /// store was lost, with `NSFileProviderCreateItemMayAlreadyExist` (ADR-0003,
  /// CONF-12). `path` is the clone of the system's content in the app-group
  /// staging folder, or nil for a folder or a file with no bytes on disk. The
  /// app matches the item to a row by parent and filename and answers it, so the
  /// system adopts the rebuilt identifier without touching the file; no row
  /// leaves the call to create the item the ordinary way.
  case reimport(
    id: UUID,
    domain: String,
    parent: String?,
    name: String,
    kind: String,
    path: String?,
    inTrash: Bool
  )
  /// The extension cloned the system's content into the upload staging folder
  /// and asks the app to upload it. `parent` and `name` are what the call asks
  /// the item to be after the save; `targetParent` and `targetName` are where
  /// the content goes, so a save that also renames still uploads a Version of
  /// the item rather than a new file. The call completes once MEGA has the node
  /// and the app wrote its row (ADR-0012).
  case upload(
    id: UUID,
    domain: String,
    item: String,
    template: String?,
    parent: String?,
    name: String,
    renames: Bool,
    moves: Bool,
    targetParent: String?,
    targetName: String,
    kind: String,
    path: String?,
    version: SocketItemVersion?
  )
  /// The extension asks the app to rename or move an item without content. A
  /// nil `parent` is the Drive root, the Trash container's raw value is the
  /// Rubbish Bin, and any other value is the destination folder (ADR-0005).
  case modify(id: UUID, domain: String, item: String, parent: String?, name: String)
  /// The extension asks the app to delete an item. Outside the Rubbish Bin that
  /// moves it there; inside it, the item is deleted for good (ADR-0005). The
  /// version is the one Finder deleted; it lets a retry tell an already-applied
  /// move to the Trash from a fresh permanent delete.
  case delete(
    id: UUID, domain: String, item: String, recursive: Bool, version: SocketItemVersion?)
}

/// The File Provider item version a delete call started from.
public struct SocketItemVersion: Sendable, Equatable, Codable {
  public let content: Data
  public let metadata: Data

  public init(content: Data, metadata: Data) {
    self.content = content
    self.metadata = metadata
  }
}

/// Work the app reports before it answers.
public enum SocketProgress: Sendable, Equatable {
  case started(id: UUID)
  /// The bytes a download has written and the size it is heading for.
  case download(id: UUID, transferred: Int64, total: Int64)
  /// The bytes MEGA has taken of an upload and the file's size.
  case upload(id: UUID, transferred: Int64, total: Int64)
}

/// The File Provider error a failed write maps to (ADR-0012). Uploads,
/// creations, renames, moves and deletes answer with it.
public enum SocketUploadFailureCode: String, Sendable, Equatable, Codable {
  case serverUnreachable
  case notAuthenticated
  case insufficientQuota
  case cannotSynchronize
  /// A folder with children was deleted without the system's recursive option.
  case directoryNotEmpty
  /// The item MEGA deleted has nothing left to change (ADR-0005, CONF-7).
  case noSuchItem
  /// Another writer made a new Version after Finder read the item, so the
  /// system puts it back on disk (ADR-0005, CONF-7).
  case deletionRejected
}

/// The fields of a socket item that are not its identity.
public struct SocketItemMetadata: Sendable, Equatable {
  public let parent: String?
  public let size: Int64?
  public let creationDate: Double
  public let modificationDate: Double?
  public let inTrash: Bool

  public init(
    parent: String?,
    size: Int64?,
    creationDate: Double,
    modificationDate: Double?,
    inTrash: Bool = false
  ) {
    self.parent = parent
    self.size = size
    self.creationDate = creationDate
    self.modificationDate = modificationDate
    self.inTrash = inTrash
  }
}

/// One item as the socket carries it after a write committed. It is the store
/// row without its journal sequence, which Finder never reads.
public struct SocketItem: Sendable, Equatable, Codable {
  public let identifier: String
  public let parent: String?
  public let name: String
  public let kind: String
  public let size: Int64?
  public let creationDate: Double
  public let modificationDate: Double?
  public let handle: String
  /// True when the row is a direct child of the Rubbish Bin, so the extension
  /// reports the Trash container as its parent.
  public let inTrash: Bool

  public init(
    identifier: String,
    name: String,
    kind: String,
    handle: String,
    metadata: SocketItemMetadata
  ) {
    self.identifier = identifier
    self.parent = metadata.parent
    self.name = name
    self.kind = kind
    self.size = metadata.size
    self.creationDate = metadata.creationDate
    self.modificationDate = metadata.modificationDate
    self.handle = handle
    self.inTrash = metadata.inTrash
  }

  private enum CodingKeys: String, CodingKey {
    case identifier
    case parent
    case name
    case kind
    case size
    case creationDate
    case modificationDate
    case handle
    case inTrash
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      identifier: try container.decode(String.self, forKey: .identifier),
      name: try container.decode(String.self, forKey: .name),
      kind: try container.decode(String.self, forKey: .kind),
      handle: try container.decode(String.self, forKey: .handle),
      metadata: SocketItemMetadata(
        parent: try container.decodeIfPresent(String.self, forKey: .parent),
        size: try container.decodeIfPresent(Int64.self, forKey: .size),
        creationDate: try container.decode(Double.self, forKey: .creationDate),
        modificationDate: try container.decodeIfPresent(Double.self, forKey: .modificationDate),
        inTrash: try container.decodeIfPresent(Bool.self, forKey: .inTrash) ?? false
      )
    )
  }

  public init(_ item: StoredItem) {
    self.init(
      identifier: item.identifier.hex,
      name: item.name,
      kind: item.kind == .folder ? "folder" : "file",
      handle: item.handle.hex,
      metadata: SocketItemMetadata(
        parent: item.parent?.hex,
        size: item.size,
        creationDate: item.creationDate.timeIntervalSince1970,
        modificationDate: item.modificationDate?.timeIntervalSince1970,
        inTrash: item.inTrash
      )
    )
  }

  public var stored: StoredItem {
    StoredItem(
      identifier: ItemIdentifier(hex: identifier) ?? ItemIdentifier(rawValue: 1),
      handle: MegaHandle(hex: handle) ?? MegaHandle(0),
      parent: parent.flatMap(ItemIdentifier.init(hex:)),
      name: name,
      kind: kind == "folder" ? .folder : .file,
      size: size,
      creationDate: Date(timeIntervalSince1970: creationDate),
      modificationDate: modificationDate.map(Date.init(timeIntervalSince1970:)),
      fingerprint: nil,
      inTrash: inTrash,
      sequence: 0
    )
  }
}

/// One item's image in a `fetchThumbnails` answer. `data` is MEGA's bytes as
/// stored, padding included, or nil when MEGA has no image for the file's
/// content version. `failure` names why that item's fetch failed; the extension
/// answers only that item with an error.
public struct SocketThumbnail: Sendable, Equatable, Codable {
  public let item: String
  public let data: Data?
  public let failure: String?

  public init(item: String, data: Data?, failure: String?) {
    self.item = item
    self.data = data
    self.failure = failure
  }
}

/// The app's answer to a request.
public enum SocketAnswer: Sendable, Equatable {
  case appDescription(id: UUID, text: String)
  /// The staged file's path and the MEGA handle of the bytes it holds. The
  /// handle is the downloaded version, which can be older than the row by the
  /// time the call ends.
  case contents(id: UUID, path: String, handle: String)
  /// A partial call's clone of the streamed cache and the range to take from
  /// it, in the bytes' content version.
  case partialContents(id: UUID, path: String, offset: Int64, length: Int64, handle: String)
  case cancelled(id: UUID)
  case failure(id: UUID, reason: String)
  /// One image per item the call named, in the order it named them.
  case thumbnails(id: UUID, images: [SocketThumbnail])
  /// The identifier the call must use for its creation.
  case creationBegun(id: UUID, item: String)
  /// The row a re-imported item already has, and whether the system must fetch
  /// its contents because the file on disk holds another Version. A nil `item`
  /// means the store has no row for it, so the call creates the item the
  /// ordinary way (ADR-0003, CONF-12).
  case reimported(id: UUID, item: SocketItem?, fetchContent: Bool)
  /// The committed row, whose handle is MEGA's new content version.
  case uploaded(id: UUID, item: SocketItem)
  /// The row MEGA's rename or move produced.
  case modified(id: UUID, item: SocketItem)
  /// The item left MEGA for good, or moved to the Rubbish Bin.
  case deleted(id: UUID)
  /// The name is taken in the target folder. `item` is the item already there,
  /// so the extension can build the system's collision error
  /// (`NSFileProviderError.h:25-30`, `195`).
  case collision(id: UUID, item: SocketItem)
  /// The Mac deleted an item MEGA has a newer Version of. `item` is the row's
  /// current state, which the system needs to put the item back on disk
  /// (`NSFileProviderError.h:51-54`, `197`; ADR-0005, CONF-7).
  case deletionRejected(id: UUID, item: SocketItem)
  case uploadFailure(id: UUID, reason: String, code: SocketUploadFailureCode)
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

extension SocketRequest {
  public var requestID: UUID {
    switch self {
    case .appDescription(let id),
      .fetchContents(let id, _, _),
      .cancelFetch(let id, _, _),
      .fetchPartialContents(let id, _, _, _, _, _),
      .cancelPartialContents(let id, _, _),
      .fetchThumbnails(let id, _, _),
      .cancelThumbnails(let id, _),
      .beginCreation(let id, _, _, _, _, _, _),
      .reimport(let id, _, _, _, _, _, _),
      .upload(let id, _, _, _, _, _, _, _, _, _, _, _, _),
      .modify(let id, _, _, _, _),
      .delete(let id, _, _, _, _):
      return id
    }
  }

  /// The command name, safe for a log line.
  public var commandName: String {
    switch self {
    case .appDescription: return "appDescription"
    case .fetchContents: return "fetchContents"
    case .cancelFetch: return "cancelFetch"
    case .fetchPartialContents: return "fetchPartialContents"
    case .cancelPartialContents: return "cancelPartialContents"
    case .fetchThumbnails: return "fetchThumbnails"
    case .cancelThumbnails: return "cancelThumbnails"
    case .beginCreation: return "beginCreation"
    case .reimport: return "reimport"
    case .upload: return "upload"
    case .modify: return "modify"
    case .delete: return "delete"
    }
  }
}

/// Length-prefixed JSON frames: a 4-byte big-endian length, then the body.
public enum SocketFrame<Message: Codable> {
  /// A `fetchThumbnails` call holds up to 10 items and answers with MEGA's
  /// previews, which run 9 to 93 KB each and travel base64-encoded in one JSON
  /// answer (`docs/research/mega-thumbnails.md`). That is about 1.3 MB, and a
  /// PNG or WebP preview can be larger, so the frame limit leaves headroom for
  /// the call instead of the 1 MiB that sufficed for paths alone.
  public static var maximumLength: Int { 8 << 20 }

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
