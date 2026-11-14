#if KUMO_DEBUG
  import Foundation

  // The wire format keeps one case per message kind in one place, so a reader
  // sees the whole protocol in one file.
  // swiftlint:disable file_length

  extension DebugRequest: Codable {
    private enum CodingKeys: String, CodingKey {
      case kind
      case id
      case email
      case password
      case account
      case timeout
      case path
      case identifier
      case source
      case itemKind
      case operation
      case destination
      case name
      case parentPath
      case point
      case bytesPerSecond
      case conflictsAndErrors
      case finishedUploads
    }

    private enum Kind: String, Codable {
      case signIn
      case driveStates
      case waitUntilStable
      case readRow
      case evictItem
      case evictIdentifier
      case holdWorkingSetSignal
      case releaseWorkingSetSignal
      case forceCatchUp
      case forceReload
      case placeItem
      case changeItem
      case armEdit
      case armStopPoint
      case waitForStopPoint
      case releaseStopPoint
      case readLocalName
      case uploadStates
      case setUploadSpeed
      case setNotificationSwitches
      case deliveredNotifications
      case quit
      case showQuitPrompt
    }

    // The wire format's one case per message kind.
    // swiftlint:disable:next function_body_length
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
      case .evictIdentifier:
        self = .evictIdentifier(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          identifier: try container.decode(String.self, forKey: .identifier)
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
      case .placeItem:
        self = .placeItem(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          path: try container.decode(String.self, forKey: .path),
          source: try container.decodeIfPresent(String.self, forKey: .source),
          kind: try container.decode(String.self, forKey: .itemKind)
        )
      case .changeItem:
        self = .changeItem(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          operation: try container.decode(String.self, forKey: .operation),
          path: try container.decode(String.self, forKey: .path),
          destination: try container.decodeIfPresent(String.self, forKey: .destination)
        )
      case .armEdit:
        self = .armEdit(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          path: try container.decode(String.self, forKey: .path),
          name: try container.decodeIfPresent(String.self, forKey: .name),
          parentPath: try container.decodeIfPresent(String.self, forKey: .parentPath)
        )
      case .armStopPoint:
        self = .armStopPoint(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          point: try container.decode(String.self, forKey: .point)
        )
      case .waitForStopPoint:
        self = .waitForStopPoint(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          point: try container.decode(String.self, forKey: .point),
          timeout: try container.decode(TimeInterval.self, forKey: .timeout)
        )
      case .releaseStopPoint:
        self = .releaseStopPoint(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          point: try container.decode(String.self, forKey: .point)
        )
      case .readLocalName:
        self = .readLocalName(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          identifier: try container.decode(String.self, forKey: .identifier)
        )
      case .uploadStates:
        self = .uploadStates(
          id: id,
          account: try container.decode(String.self, forKey: .account)
        )
      case .setUploadSpeed:
        self = .setUploadSpeed(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          bytesPerSecond: try container.decode(Int64.self, forKey: .bytesPerSecond)
        )
      case .setNotificationSwitches:
        self = .setNotificationSwitches(
          id: id,
          conflictsAndErrors: try container.decode(Bool.self, forKey: .conflictsAndErrors),
          finishedUploads: try container.decode(Bool.self, forKey: .finishedUploads)
        )
      case .deliveredNotifications:
        self = .deliveredNotifications(id: id)
      case .quit:
        self = .quit(id: id)
      case .showQuitPrompt:
        self = .showQuitPrompt(id: id)
      }
    }

    // The wire format's one case per message kind.
    // swiftlint:disable:next function_body_length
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
      case .evictIdentifier(let id, let account, let identifier):
        try container.encode(Kind.evictIdentifier, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(identifier, forKey: .identifier)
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
      case .placeItem(let id, let account, let path, let source, let kind):
        try container.encode(Kind.placeItem, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(path, forKey: .path)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encode(kind, forKey: .itemKind)
      case .changeItem(let id, let account, let operation, let path, let destination):
        try container.encode(Kind.changeItem, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(operation, forKey: .operation)
        try container.encode(path, forKey: .path)
        try container.encodeIfPresent(destination, forKey: .destination)
      case .armEdit(let id, let account, let path, let name, let parentPath):
        try container.encode(Kind.armEdit, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(path, forKey: .path)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(parentPath, forKey: .parentPath)
      case .armStopPoint(let id, let account, let point):
        try container.encode(Kind.armStopPoint, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(point, forKey: .point)
      case .waitForStopPoint(let id, let account, let point, let timeout):
        try container.encode(Kind.waitForStopPoint, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(point, forKey: .point)
        try container.encode(timeout, forKey: .timeout)
      case .releaseStopPoint(let id, let account, let point):
        try container.encode(Kind.releaseStopPoint, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(point, forKey: .point)
      case .readLocalName(let id, let account, let identifier):
        try container.encode(Kind.readLocalName, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(identifier, forKey: .identifier)
      case .uploadStates(let id, let account):
        try container.encode(Kind.uploadStates, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
      case .setUploadSpeed(let id, let account, let bytesPerSecond):
        try container.encode(Kind.setUploadSpeed, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(bytesPerSecond, forKey: .bytesPerSecond)
      case .setNotificationSwitches(let id, let conflictsAndErrors, let finishedUploads):
        try container.encode(Kind.setNotificationSwitches, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(conflictsAndErrors, forKey: .conflictsAndErrors)
        try container.encode(finishedUploads, forKey: .finishedUploads)
      case .deliveredNotifications(let id):
        try container.encode(Kind.deliveredNotifications, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .quit(let id):
        try container.encode(Kind.quit, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .showQuitPrompt(let id):
        try container.encode(Kind.showQuitPrompt, forKey: .kind)
        try container.encode(id, forKey: .id)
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
      case uploads
      case applied
      case name
      case notifications
      case authorization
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
