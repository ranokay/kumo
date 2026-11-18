import Foundation
import Testing

@testable import KumoLogic

@Suite("Debug protocol")
struct DebugProtocolTests {
  @Test func everyRequestRoundTrips() throws {
    let id = UUID()
    let requests: [DebugRequest] = [
      .signIn(id: id, email: "kumo@example.com", password: "not-logged"),
      .driveStates(id: id),
      .waitUntilStable(id: id, account: "kumo@example.com", timeout: 60),
      .readRow(id: id, account: "kumo@example.com", path: "Photos/a.jpg"),
      .evictItem(id: id, account: "kumo@example.com", path: "Photos/a.jpg"),
      .evictIdentifier(id: id, account: "kumo@example.com", identifier: "0123456789abcdef"),
      .placeItem(
        id: id,
        account: "kumo@example.com",
        path: "Kumo tests/run/a.txt",
        source: FileManager.default.temporaryDirectory
          .appendingPathComponent("source.txt").path,
        kind: "file"
      ),
      .holdWorkingSetSignal(id: id, account: "kumo@example.com"),
      .releaseWorkingSetSignal(id: id, account: "kumo@example.com"),
      .forceCatchUp(id: id, account: "kumo@example.com"),
      .forceReload(id: id, account: "kumo@example.com"),
      .armStopPoint(id: id, account: "kumo@example.com", point: "upload-commit"),
      .waitForStopPoint(
        id: id, account: "kumo@example.com", point: "upload-commit", timeout: 30),
      .releaseStopPoint(id: id, account: "kumo@example.com", point: "upload-commit"),
      .readLocalName(id: id, account: "kumo@example.com", identifier: "0123456789abcdef"),
      .showSignInWindow(id: id, step: "wrong-code"),
    ]
    for request in requests {
      let envelope = DebugRequestEnvelope(token: "test-token", request: request)
      var buffer = try SocketFrame<DebugMessage>.encode(.request(envelope))
      #expect(try SocketFrame<DebugMessage>.decode(from: &buffer) == .request(envelope))
      #expect(buffer.isEmpty)
    }

  }

  @Test func everyAnswerRoundTrips() throws {
    let id = UUID()
    let answers: [DebugAnswer] = [
      .signedIn(id: id, email: "kumo@example.com", path: .resumed),
      .driveStates(
        id: id,
        drives: [
          DebugDriveState(
            identifier: "kumo-debug",
            displayName: "Kumo Dev Debug",
            userEnabled: true,
            finderPath: "/Users/test/Library/CloudStorage/Kumo-KumoDevDebug"
          )
        ]
      ),
      .stable(id: id, elapsed: 1.5),
      .row(
        id: id,
        row: DebugRow(
          identity: .init(
            identifier: "0123456789abcdef",
            handle: "fedcba9876543210",
            parent: nil,
            name: "budget.csv"
          ),
          details: .init(
            kind: "file",
            size: 76,
            creationDate: Date(timeIntervalSince1970: 1_792_118_608),
            modificationDate: Date(timeIntervalSince1970: 1_792_118_555),
            fingerprint: "DAUw3oQ-fDOaGB1LBGHD3fPK1QQbj9Fq",
            sequence: 7
          )
        )
      ),
      .signalHeld(id: id),
      .signalReleased(id: id),
      .caughtUp(id: id),
      .reloaded(id: id),
      .itemPlaced(id: id),
      .stopArmed(id: id),
      .stopped(id: id),
      .stopReleased(id: id),
      .localName(id: id, name: "budget (Conflicted copy 2026-10-20 14.32).csv"),
      .localName(id: id, name: nil),
      .signInWindowShown(id: id),
      .failure(id: id, reason: "no row"),
    ]
    for answer in answers {
      var buffer = try SocketFrame<DebugMessage>.encode(.answer(answer))
      #expect(try SocketFrame<DebugMessage>.decode(from: &buffer) == .answer(answer))
      #expect(buffer.isEmpty)
    }
  }

  @Test func aSignInRequestNeverPrintsItsPassword() {
    let request = DebugRequest.signIn(
      id: UUID(),
      email: "kumo@example.com",
      password: "hunter2-do-not-log"
    )

    #expect(!request.description.contains("hunter2-do-not-log"))
    #expect(!request.debugDescription.contains("hunter2-do-not-log"))
    #expect(request.description.contains("redacted"))
  }

  @Test func theAuthorizerChecksThePerRunToken() {
    let id = UUID()
    let request = DebugRequest.driveStates(id: id)
    let authorizer = DebugAuthorizer(token: "right-token")

    #expect(
      authorizer.isAuthorized(DebugRequestEnvelope(token: "right-token", request: request)))
    #expect(
      !authorizer.isAuthorized(DebugRequestEnvelope(token: "wrong-token", request: request)))
    #expect(
      !DebugAuthorizer(token: "").isAuthorized(
        DebugRequestEnvelope(token: "", request: request)))
  }

  @Test func theTokenRoundTripsAndIsPrivate() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-token-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("DebugSocket.token")

    try DebugToken.write("per-run-token", to: url)

    #expect(DebugToken.read(from: url) == "per-run-token")
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
  }

  @Test func theClientAndServerExchangeTypedCommands() throws {
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("k-\(UUID().uuidString.prefix(8)).sock")
    let server = try UnixSocketServer<DebugMessage>(path: path) { message, _ in
      guard case .request(let envelope) = message,
        case .driveStates(let id) = envelope.request
      else {
        return []
      }
      return [
        .answer(
          .driveStates(
            id: id,
            drives: [
              DebugDriveState(
                identifier: "kumo-debug",
                displayName: "Kumo Dev Debug",
                userEnabled: false,
                finderPath: nil
              )
            ]
          )
        )
      ]
    }
    server.start()
    defer { server.stop() }

    let answer = try DebugSocketClient(path: path, token: "test-token")
      .send(.driveStates(id: UUID()))
    guard case .driveStates(_, let drives) = answer else {
      Issue.record("expected drive states, got \(answer)")
      return
    }
    #expect(drives.map(\.identifier) == ["kumo-debug"])
    #expect(drives.first?.userEnabled == false)
  }
}
