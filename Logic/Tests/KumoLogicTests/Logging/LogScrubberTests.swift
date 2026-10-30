import Foundation
import Testing

@testable import KumoLogic

/// DIAG-2: every secret shape is scrubbed from Kumo's lines and the SDK's
/// before it reaches the file, and values Kumo keeps survive.
@Suite("DIAG-2: log scrubbing")
struct LogScrubberTests {
  struct Secret: Sendable, CustomTestStringConvertible {
    let name: String
    let value: String
    let kumoLine: String
    let sdkLine: String

    var testDescription: String { name }

    static let all: [Secret] = [
      Secret(
        name: "password",
        value: "hunter2-trombone",
        kumoLine: "password=hunter2-trombone",
        sdkLine: #"{"password":"hunter2-trombone"}"#
      ),
      Secret(
        name: "two-factor code",
        value: "481516",
        kumoLine: "mfa=481516",
        sdkLine: #"{"email":"ada@example.com","mfa":"481516"}"#
      ),
      Secret(
        name: "Session",
        value: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEy",
        kumoLine:
          "session=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEy",
        sdkLine:
          #"{"session":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEy"}"#
      ),
      Secret(
        name: "session ID",
        value: "Zr9vW3xI0s8mB5kP2nQ4uY6tR1aC7dF0gH3jL5mN9pS",
        kumoLine: "sid=Zr9vW3xI0s8mB5kP2nQ4uY6tR1aC7dF0gH3jL5mN9pS",
        sdkLine:
          "target URL: https://g.api.mega.co.nz/cs?id=123&sid=Zr9vW3xI0s8mB5kP2nQ4uY6tR1aC7dF0gH3jL5mN9pS&n=1"
      ),
      Secret(
        name: "sessionid label",
        value: "pjgrnyxbay",
        kumoLine: "sessionid: pjgrnyxbay",
        sdkLine: "DB transaction COMMIT (sessionid: pjgrnyxbay)"
      ),
      Secret(
        name: "privk",
        value: "cHJpdmsxMjM0NTY3ODkw",
        kumoLine: "privk=cHJpdmsxMjM0NTY3ODkw",
        sdkLine: #"{"privk":"cHJpdmsxMjM0NTY3ODkw"}"#
      ),
      Secret(
        name: "k",
        value: "c2VjcmV0LWtleQ",
        kumoLine: "k=c2VjcmV0LWtleQ",
        sdkLine: #"{"k":"c2VjcmV0LWtleQ"}"#
      ),
      Secret(
        name: "sek",
        value: "c2VjcmV0LXNla2tleQ",
        kumoLine: "sek=c2VjcmV0LXNla2tleQ",
        sdkLine: #"{"sek":"c2VjcmV0LXNla2tleQ"}"#
      ),
      Secret(
        name: "csid",
        value: "Y3NpZC0xMjM0NTY3ODkw",
        kumoLine: "csid=Y3NpZC0xMjM0NTY3ODkw",
        sdkLine: #"{"csid":"Y3NpZC0xMjM0NTY3ODkw"}"#
      ),
      Secret(
        name: "login payload uh",
        value: "dWgtZGVyaXZlZC1mcm9tLXBhc3N3b3Jk",
        kumoLine: "uh=dWgtZGVyaXZlZC1mcm9tLXBhc3N3b3Jk",
        sdkLine: #"{"email":"ada@example.com","uh":"dWgtZGVyaXZlZC1mcm9tLXBhc3N3b3Jk"}"#
      ),
      Secret(
        name: "mega.nz link key",
        value: "S0m3S3cr3tL1nkK3y",
        kumoLine: "https://mega.nz/file/AbCdEfGh#S0m3S3cr3tL1nkK3y",
        sdkLine: "public link https://mega.nz/folder/IjKlMnOp#S0m3S3cr3tL1nkK3y"
      ),
      Secret(
        name: "cache database name",
        value: "abcdefghijklmnopqrstuvwxyz0123456789",
        kumoLine: "cache megaclient_statecache16_abcdefghijklmnopqrstuvwxyz0123456789.db",
        sdkLine:
          "Using an upgraded DB: /Users/ada/Library/State/megaclient_statecache16_prefs.db"
      ),
    ]
  }

  @Test(arguments: Secret.all)
  func removesTheSecretFromKumoLinesAndSDKLines(secret: Secret) throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let logger = KumoLogger(process: "test", directory: directory)

    logger.error(
      "sign-in failed",
      .error(domain: "mega", code: -14, description: secret.kumoLine)
    )
    logger.logSDK(
      time: "12:00:00",
      level: 4,
      source: "megaapi_impl.cpp:1",
      message: secret.sdkLine,
      account: "account-a"
    )
    logger.flush()

    let text = try LogTestFiles.allText(in: directory)
    #expect(!text.contains(secret.value), "\(secret.name) reached the file: \(text)")
    #expect(text.contains(LogScrubber.marker), "the scrubber did not mark \(secret.name)")
  }

  @Test("Kumo's own identifiers and prose survive")
  func keepsNonSecretValues() throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let logger = KumoLogger(process: "test", directory: directory)
    let identifier = "0123456789abcdef"
    let handle = "fedcba9876543210"
    let path =
      "/Users/ada/Library/Group Containers/GROUP.dev.ranokay.kumo.dev/ItemStore/06ea9fe1-7395-430d-b204-da6106d4c31c.sqlite"

    logger.info(
      "item wrote",
      .identifier(identifier),
      .userHandle(MegaHandle(0xFEDC_BA98_7654_3210)),
      .path(path)
    )
    logger.info("the key is in the session folder")
    logger.logSDK(
      time: "12:00:00",
      level: 3,
      source: "file.cpp:1",
      message: "node \(identifier) handle \(handle) key session",
      account: nil
    )
    logger.flush()

    let lines = try LogTestFiles.lines(in: directory)
    let text = try LogTestFiles.allText(in: directory)
    #expect(text.contains(identifier))
    #expect(text.contains(handle))
    #expect(
      lines.contains { ($0["message"] as? String)?.contains("key is in the session") == true })
    let fields = lines.compactMap { $0["fields"] as? [String: Any] }
    #expect(fields.contains { $0["identifier"] as? String == identifier })
    #expect(fields.contains { $0["user_handle"] as? String == handle })
    #expect(fields.contains { $0["path"] as? String == path }, "\(fields)")
  }
}
