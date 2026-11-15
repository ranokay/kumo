#if KUMO_DEBUG
  import Foundation

  /// The answers' wire format, kept apart from the requests' so each file holds
  /// one direction of the typed protocol.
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
      case uploads
      case applied
      case name
      case notifications
      case authorization
      case itemCount
      case epoch
      case offline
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
      case itemPlaced
      case itemChanged
      case editArmed
      case stopArmed
      case stopped
      case stopReleased
      case localName
      case uploads
      case uploadSpeedSet
      case notificationSwitchesSet
      case deliveredNotifications
      case itemStoreDeleted
      case offlineSet
      case quitting
      case quitPromptShown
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
      case .itemPlaced:
        self = .itemPlaced(id: id)
      case .itemChanged:
        self = .itemChanged(id: id)
      case .editArmed:
        self = .editArmed(id: id)
      case .stopArmed:
        self = .stopArmed(id: id)
      case .stopped:
        self = .stopped(id: id)
      case .stopReleased:
        self = .stopReleased(id: id)
      case .localName:
        self = .localName(
          id: id, name: try container.decodeIfPresent(String.self, forKey: .name))
      case .uploads:
        self = .uploads(
          id: id,
          uploads: try container.decode([DebugUpload].self, forKey: .uploads)
        )
      case .uploadSpeedSet:
        self = .uploadSpeedSet(
          id: id, applied: try container.decode(Bool.self, forKey: .applied))
      case .notificationSwitchesSet:
        self = .notificationSwitchesSet(id: id)
      case .deliveredNotifications:
        self = .deliveredNotifications(
          id: id,
          notifications: try container.decode(
            [DebugDeliveredNotification].self, forKey: .notifications),
          authorization: try container.decode(String.self, forKey: .authorization)
        )
      case .quitting:
        self = .quitting(id: id)
      case .quitPromptShown:
        self = .quitPromptShown(id: id)
      case .itemStoreDeleted:
        self = .itemStoreDeleted(
          id: id,
          itemCount: try container.decode(Int.self, forKey: .itemCount),
          epoch: try container.decode(String.self, forKey: .epoch)
        )
      case .offlineSet:
        self = .offlineSet(
          id: id, offline: try container.decode(Bool.self, forKey: .offline))
      case .failure:
        self = .failure(
          id: id,
          reason: try container.decode(String.self, forKey: .reason)
        )
      }
    }

    // The wire format's one case per message kind.
    // swiftlint:disable:next function_body_length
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
      case .itemPlaced(let id):
        try container.encode(Kind.itemPlaced, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .itemChanged(let id):
        try container.encode(Kind.itemChanged, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .editArmed(let id):
        try container.encode(Kind.editArmed, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .stopArmed(let id):
        try container.encode(Kind.stopArmed, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .stopped(let id):
        try container.encode(Kind.stopped, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .stopReleased(let id):
        try container.encode(Kind.stopReleased, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .localName(let id, let name):
        try container.encode(Kind.localName, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(name, forKey: .name)
      case .uploads(let id, let uploads):
        try container.encode(Kind.uploads, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(uploads, forKey: .uploads)
      case .uploadSpeedSet(let id, let applied):
        try container.encode(Kind.uploadSpeedSet, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(applied, forKey: .applied)
      case .notificationSwitchesSet(let id):
        try container.encode(Kind.notificationSwitchesSet, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .deliveredNotifications(let id, let notifications, let authorization):
        try container.encode(Kind.deliveredNotifications, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(notifications, forKey: .notifications)
        try container.encode(authorization, forKey: .authorization)
      case .quitting(let id):
        try container.encode(Kind.quitting, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .quitPromptShown(let id):
        try container.encode(Kind.quitPromptShown, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .itemStoreDeleted(let id, let itemCount, let epoch):
        try container.encode(Kind.itemStoreDeleted, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(itemCount, forKey: .itemCount)
        try container.encode(epoch, forKey: .epoch)
      case .offlineSet(let id, let offline):
        try container.encode(Kind.offlineSet, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(offline, forKey: .offline)
      case .failure(let id, let reason):
        try container.encode(Kind.failure, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(reason, forKey: .reason)
      }
    }
  }
#endif
