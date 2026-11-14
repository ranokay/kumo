import Foundation
import Testing

@testable import KumoLogic

struct SocketMessageTests {
  private let id: UUID

  init() throws {
    self.id = try #require(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
  }

  @Test func requestRoundTrips() throws {
    let message = SocketMessage.request(.appDescription(id: id))
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func progressRoundTrips() throws {
    let message = SocketMessage.progress(.started(id: id))
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func answeredAnswerRoundTrips() throws {
    let message = SocketMessage.answer(.appDescription(id: id, text: "Kumo answered"))
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func failedAnswerRoundTrips() throws {
    let message = SocketMessage.answer(.failure(id: id, reason: "app quit"))
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func beginCreationRoundTrips() throws {
    let message = SocketMessage.request(
      .beginCreation(
        id: id,
        domain: "domain",
        template: "7C0F1D2A-0000-4000-8000-000000000001",
        parent: "0123456789abcdef",
        name: "notes.txt",
        kind: "file",
        deletionConflicted: false
      )
    )
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func thumbnailRequestsRoundTrip() throws {
    let requests: [SocketMessage] = [
      .request(
        .fetchThumbnails(
          id: id,
          domain: "domain",
          items: ["0123456789abcdef", "fedcba9876543210"]
        )),
      .request(.cancelThumbnails(id: id, domain: "domain")),
    ]
    for request in requests {
      let data = try JSONEncoder().encode(request)
      #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == request)
    }
  }

  @Test func thumbnailAnswerRoundTripsWithBytesAndNoImage() throws {
    let images = [
      SocketThumbnail(
        item: "0123456789abcdef",
        data: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x7F, 0x00, 0x00]),
        failure: nil
      ),
      SocketThumbnail(item: "fedcba9876543210", data: nil, failure: nil),
      SocketThumbnail(item: "0011223344556677", data: nil, failure: "MEGA error -11"),
    ]
    let message = SocketMessage.answer(.thumbnails(id: id, images: images))
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
  }

  @Test func uploadRoundTrips() throws {
    let uploadPath = FileManager.default.temporaryDirectory
      .appendingPathComponent("Uploads/domain/0123456789abcdef").path
    let request = SocketMessage.request(
      .upload(
        id: id,
        domain: "domain",
        item: "0123456789abcdef",
        template: "7C0F1D2A-0000-4000-8000-000000000001",
        parent: nil,
        name: "notes.txt",
        renames: true,
        moves: true,
        targetParent: nil,
        targetName: "notes.txt",
        kind: "file",
        path: uploadPath,
        version: nil
      )
    )
    let data = try JSONEncoder().encode(request)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == request)

    let progress = SocketMessage.progress(
      .upload(id: id, transferred: 38, total: 76))
    let progressData = try JSONEncoder().encode(progress)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: progressData) == progress)
  }

  @Test func uploadKeepsANilTargetParentWhenTheRequestNamesTheParent() throws {
    let request = SocketMessage.request(
      .upload(
        id: id,
        domain: "domain",
        item: "0123456789abcdef",
        template: nil,
        parent: "fedcba9876543210",
        name: "notes.txt",
        renames: false,
        moves: false,
        targetParent: nil,
        targetName: "notes.txt",
        kind: "file",
        path: "/Uploads/domain/0123456789abcdef",
        version: nil
      )
    )
    let data = try JSONEncoder().encode(request)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == request)
  }

  @Test func uploadAnswersRoundTrip() throws {
    let item = SocketItem(
      identifier: "0123456789abcdef",
      name: "notes.txt",
      kind: "file",
      handle: "00000000000000aa",
      metadata: SocketItemMetadata(
        parent: "fedcba9876543210",
        size: 76,
        creationDate: 1_800_000_000,
        modificationDate: 1_800_000_001
      )
    )
    let answers: [SocketMessage] = [
      .answer(.creationBegun(id: id, item: "0123456789abcdef")),
      .answer(.uploaded(id: id, item: item)),
      .answer(.collision(id: id, item: item)),
      .answer(.uploadFailure(id: id, reason: "MEGA did not answer", code: .serverUnreachable)),
    ]
    for message in answers {
      let data = try JSONEncoder().encode(message)
      #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
    }
  }

  @Test func anOlderItemWithoutTrashStateDecodes() throws {
    let json = Data(
      #"{"identifier":"0123456789abcdef","parent":null,"name":"notes.txt","kind":"file","size":76,"creationDate":1800000000,"handle":"00000000000000aa"}"#
        .utf8
    )
    let item = try JSONDecoder().decode(SocketItem.self, from: json)
    #expect(item.inTrash == false)
  }

  @Test func uploadDecodesFromPinnedJSON() throws {
    let json = Data(
      #"{"request":{"kind":"upload","id":"11111111-2222-3333-4444-555555555555","domain":"d","item":"0123456789abcdef","name":"a.txt","itemKind":"file"}}"#
        .utf8
    )
    #expect(
      try JSONDecoder().decode(SocketMessage.self, from: json)
        == .request(
          .upload(
            id: id,
            domain: "d",
            item: "0123456789abcdef",
            template: nil,
            parent: nil,
            name: "a.txt",
            renames: true,
            moves: true,
            targetParent: nil,
            targetName: "a.txt",
            kind: "file",
            path: nil,
            version: nil
          )
        )
    )
  }

  @Test
  func modifyAndDeleteRoundTrip() throws {
    let requests: [SocketMessage] = [
      .request(
        .modify(
          id: id,
          domain: "domain",
          item: "0123456789abcdef",
          parent: FinderContainer.trashIdentifier,
          name: "renamed.txt"
        )
      ),
      .request(
        .modify(
          id: id,
          domain: "domain",
          item: "0123456789abcdef",
          parent: nil,
          name: "renamed.txt"
        )
      ),
      .request(
        .delete(
          id: id, domain: "domain", item: "0123456789abcdef", recursive: true,
          version: SocketItemVersion(content: Data([1]), metadata: Data([2])))
      ),
    ]
    for message in requests {
      let data = try JSONEncoder().encode(message)
      #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
    }

    let item = SocketItem(
      identifier: "0123456789abcdef",
      name: "renamed.txt",
      kind: "file",
      handle: "00000000000000aa",
      metadata: SocketItemMetadata(
        parent: nil,
        size: 76,
        creationDate: 1_800_000_000,
        modificationDate: 1_800_000_001,
        inTrash: true
      )
    )
    let answers: [SocketMessage] = [
      .answer(.modified(id: id, item: item)),
      .answer(.deleted(id: id)),
      .answer(.uploadFailure(id: id, reason: "folder not empty", code: .directoryNotEmpty)),
    ]
    for message in answers {
      let data = try JSONEncoder().encode(message)
      #expect(try JSONDecoder().decode(SocketMessage.self, from: data) == message)
    }
    #expect(item.stored.inTrash)
  }

  @Test func aTrashedItemPresentsTheTrashAsItsParent() {
    let row = StoredItem(
      identifier: ItemIdentifier(rawValue: 0x1234),
      handle: MegaHandle(0xAA),
      parent: nil,
      name: "old.txt",
      kind: .file,
      size: 3,
      creationDate: Date(timeIntervalSince1970: 1_800_000_000),
      modificationDate: nil,
      fingerprint: nil,
      inTrash: true,
      sequence: 1
    )
    let withoutTrash = StoredItem(
      identifier: row.identifier,
      handle: row.handle,
      parent: nil,
      name: row.name,
      kind: .file,
      size: 3,
      creationDate: row.creationDate,
      modificationDate: nil,
      fingerprint: nil,
      inTrash: false,
      sequence: 1
    )
    let item = ItemPresentation.present(row)
    #expect(item.parentIdentifier == FinderContainer.trashIdentifier)
    #expect(item.inTrash)
    #expect(
      item.metadataVersion
        != ItemPresentation.present(withoutTrash).metadataVersion)
  }

  @Test func requestDecodesFromPinnedJSON() throws {
    let json = Data(
      #"{"request":{"kind":"appDescription","id":"11111111-2222-3333-4444-555555555555"}}"#.utf8
    )
    #expect(
      try JSONDecoder().decode(SocketMessage.self, from: json) == .request(.appDescription(id: id)))
  }

  @Test func progressDecodesFromPinnedJSON() throws {
    let json = Data(
      #"{"progress":{"kind":"started","id":"11111111-2222-3333-4444-555555555555"}}"#.utf8)
    #expect(try JSONDecoder().decode(SocketMessage.self, from: json) == .progress(.started(id: id)))
  }

  @Test func answerDecodesFromPinnedJSON() throws {
    let json = Data(
      #"{"answer":{"kind":"appDescription","id":"11111111-2222-3333-4444-555555555555","text":"Kumo answered"}}"#
        .utf8
    )
    #expect(
      try JSONDecoder().decode(SocketMessage.self, from: json)
        == .answer(.appDescription(id: id, text: "Kumo answered"))
    )
  }

  @Test func failureDecodesFromPinnedJSON() throws {
    let json = Data(
      #"{"answer":{"kind":"failure","id":"11111111-2222-3333-4444-555555555555","reason":"app quit"}}"#
        .utf8
    )
    #expect(
      try JSONDecoder().decode(SocketMessage.self, from: json)
        == .answer(.failure(id: id, reason: "app quit"))
    )
  }
}
