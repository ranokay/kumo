import Foundation
import KumoLogic
import KumoMega
import Testing

@Suite("SDK MEGA")
struct MegaSDKTests {
  @Test func callsAfterShutdownFailWithoutCrashing() async throws {
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let adapter = MegaSDKAdapter(cacheDirectory: try directory.makeCacheDirectory())
    adapter.shutdown()
    adapter.shutdown()

    do {
      _ = try await adapter.account()
      Issue.record("account answered after shutdown")
    } catch let error as MegaError {
      #expect(error == .notSignedIn)
    }
    do {
      try await adapter.fetchNodes { _ in
        // A shutdown client reports no fetch progress.
      }
      Issue.record("fetchNodes answered after shutdown")
    } catch let error as MegaError {
      #expect(error == .notSignedIn)
    }
    do {
      _ = try await adapter.uploadFile(
        at: directory.url.appendingPathComponent("x"),
        named: "x",
        in: MegaHandle(1),
        as: MegaUploadToken(),
        progress: { _ in
          // A shutdown client reports no upload progress.
        }
      )
      Issue.record("uploadFile answered after shutdown")
    } catch let error as MegaError {
      #expect(error == .notSignedIn)
    }
  }

  /// MEGA-8: ADR-0010's string, read back from MEGA's own session list.
  @Test(arguments: TestAccount.all)
  func sessionUserAgentNamesKumoAndMacOS(account: TestAccount) async throws {
    let credentials = try account.credentials()
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let adapter = MegaSDKAdapter(cacheDirectory: try directory.makeCacheDirectory())
    do {
      _ = try await adapter.signIn(email: credentials.email, password: credentials.password)
      // Read the session list only after the fetch that follows sign-in, as the
      // app does. MEGA's integration test does the same (tests/integration/
      // SdkTest_test.cpp:3435-3463); an immediate `usl` can run before the
      // server lists the new Session.
      try await adapter.fetchNodes { _ in }
      let userAgent = try await adapter.currentSessionUserAgent()
      let bundle = Bundle(for: KumoMegaClient.self)
      let version = try #require(
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      )
      let operatingSystem = ProcessInfo.processInfo.operatingSystemVersion
      // MEGA appends its platform and MegaClient suffix to every user agent
      // (`src/megaclient.cpp:2159-2162`), so the session list shows Kumo's
      // string first, followed by MEGA's own.
      let expected =
        "Kumo/\(version) (macOS \(operatingSystem.majorVersion).\(operatingSystem.minorVersion))"
      #expect(userAgent.hasPrefix(expected + " "), "session user agent was \(userAgent)")
      #expect(userAgent.contains("MegaClient/"), "session user agent was \(userAgent)")
      print("session user agent: \(userAgent)")
      try await adapter.logout()
    } catch {
      try? await adapter.logout()
      throw error
    }
  }
}
