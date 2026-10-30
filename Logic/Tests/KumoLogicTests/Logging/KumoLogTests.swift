import Foundation
import Testing

@testable import KumoLogic

/// DIAG-5: names, paths, emails and user handles reach the file only as typed
/// fields, never inside the message.
@Suite("DIAG-5: typed log fields")
struct KumoLogTests {
  @Test("personal values land under typed fields")
  func personalValuesStayInFields() throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let logger = KumoLogger(process: "test", directory: directory)
    let name = "Ada Lovelace"
    let path = "/Users/ada/Documents/secret-plan.txt"
    let email = "ada@example.com"
    let handle: UInt64 = 0x0123_4567_89AB_CDEF

    logger.info(
      "account signed in",
      .name(name),
      .path(path),
      .email(email),
      .userHandle(MegaHandle(handle))
    )
    logger.flush()

    let line = try #require(try LogTestFiles.lines(in: directory).first)
    let message = try #require(line["message"] as? String)
    #expect(message == "account signed in")
    #expect(!message.contains(name))
    #expect(!message.contains(path))
    #expect(!message.contains(email))

    let fields = try #require(line["fields"] as? [String: Any])
    #expect(fields["name"] as? String == name)
    #expect(fields["path"] as? String == path)
    #expect(fields["email"] as? String == email)
    #expect(fields["user_handle"] as? String == "0123456789abcdef")
  }

  @Test("an error description is one typed, personal field")
  func errorIsTyped() throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let logger = KumoLogger(process: "test", directory: directory)
    let description = "could not read /Users/ada/Documents/secret-plan.txt"

    logger.error(
      "enumeration failed",
      .error(domain: "fileprovider", code: 4097, description: description)
    )
    logger.flush()

    let line = try #require(try LogTestFiles.lines(in: directory).first)
    #expect(line["message"] as? String == "enumeration failed")
    let fields = try #require(line["fields"] as? [String: Any])
    let error = try #require(fields["error"] as? [String: Any])
    #expect(error["domain"] as? String == "fileprovider")
    #expect(error["code"] as? Int == 4097)
    #expect(error["description"] as? String == description)
  }

  @Test("an error keeps its own domain and code")
  func errorKeepsDomainAndCode() throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let logger = KumoLogger(process: "test", directory: directory)
    let cocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)

    logger.error("read failed", .error(cocoa))
    logger.error("mega failed", .error(MegaError.mega(code: -9, message: "not found")))
    logger.flush()

    let lines = try LogTestFiles.lines(in: directory)
    let errors = lines.compactMap {
      (($0["fields"] as? [String: Any])?["error"] as? [String: Any])
    }
    #expect(errors.count == 2)
    #expect(errors[0]["domain"] as? String == NSCocoaErrorDomain)
    #expect(errors[0]["code"] as? Int == NSFileReadNoSuchFileError)
    #expect(errors[1]["domain"] as? String == "dev.ranokay.kumo.mega")
    #expect(errors[1]["code"] as? Int == -9)
  }

  // The message type has no initializer that takes a runtime String, and its
  // interpolation has no String overload. Each line below fails to compile,
  // which is the compile-time half of DIAG-5:
  //
  //   let email = "ada@example.com"
  //   let message: LogMessage = "signed in as \(email)"
  //   let message = LogMessage("signed in as \(email)")
  //   let message = LogMessage(stringLiteral: email)
  //
  // Personal values have a typed home instead: LogField.name/path/email/
  // userHandle.
}
