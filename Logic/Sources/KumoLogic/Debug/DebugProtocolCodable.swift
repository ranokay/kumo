#if KUMO_DEBUG
  import Foundation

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
      case offline
      case code
      case step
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
      case setDownloadSpeed
      case setNotificationSwitches
      case deliveredNotifications
      case deleteItemStore
      case setOffline
      case transfers
      case cancelTransfer
      case retryFailedUploads
      case refuseUploads
      case showTransfersWindow
      case showSignInWindow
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
      case .setDownloadSpeed:
        self = .setDownloadSpeed(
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
      case .deleteItemStore:
        self = .deleteItemStore(
          id: id, account: try container.decode(String.self, forKey: .account))
      case .setOffline:
        self = .setOffline(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          offline: try container.decode(Bool.self, forKey: .offline)
        )
      case .transfers:
        self = .transfers(
          id: id, account: try container.decode(String.self, forKey: .account))
      case .cancelTransfer:
        self = .cancelTransfer(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          item: try container.decode(String.self, forKey: .identifier),
          kind: try container.decode(String.self, forKey: .itemKind)
        )
      case .retryFailedUploads:
        self = .retryFailedUploads(
          id: id, account: try container.decode(String.self, forKey: .account))
      case .refuseUploads:
        self = .refuseUploads(
          id: id,
          account: try container.decode(String.self, forKey: .account),
          code: try container.decodeIfPresent(String.self, forKey: .code)
        )
      case .showTransfersWindow:
        self = .showTransfersWindow(id: id)
      case .showSignInWindow:
        self = .showSignInWindow(
          id: id, step: try container.decode(String.self, forKey: .step))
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
      case .setDownloadSpeed(let id, let account, let bytesPerSecond):
        try container.encode(Kind.setDownloadSpeed, forKey: .kind)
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
      case .deleteItemStore(let id, let account):
        try container.encode(Kind.deleteItemStore, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
      case .setOffline(let id, let account, let offline):
        try container.encode(Kind.setOffline, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(offline, forKey: .offline)
      case .transfers(let id, let account):
        try container.encode(Kind.transfers, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
      case .cancelTransfer(let id, let account, let item, let kind):
        try container.encode(Kind.cancelTransfer, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(item, forKey: .identifier)
        try container.encode(kind, forKey: .itemKind)
      case .retryFailedUploads(let id, let account):
        try container.encode(Kind.retryFailedUploads, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
      case .refuseUploads(let id, let account, let code):
        try container.encode(Kind.refuseUploads, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encodeIfPresent(code, forKey: .code)
      case .showTransfersWindow(let id):
        try container.encode(Kind.showTransfersWindow, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .showSignInWindow(let id, let step):
        try container.encode(Kind.showSignInWindow, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(step, forKey: .step)
      case .quit(let id):
        try container.encode(Kind.quit, forKey: .kind)
        try container.encode(id, forKey: .id)
      case .showQuitPrompt(let id):
        try container.encode(Kind.showQuitPrompt, forKey: .kind)
        try container.encode(id, forKey: .id)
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
