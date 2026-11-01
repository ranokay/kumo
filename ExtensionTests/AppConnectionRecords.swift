import Foundation

struct RecordedCreation: Sendable, Equatable {
  let id: UUID
  let domain: String
  let template: String
  let parent: String?
  let name: String
  let kind: String
}

struct RecordedUpload: Sendable, Equatable {
  let id: UUID
  let domain: String
  let item: String
  let template: String?
  let parent: String?
  let name: String
  let kind: String
  let path: String?
}

struct RecordedModify: Sendable, Equatable {
  let id: UUID
  let domain: String
  let item: String
  let parent: String?
  let name: String
}

struct RecordedDelete: Sendable, Equatable {
  let id: UUID
  let domain: String
  let item: String
  let recursive: Bool
}
