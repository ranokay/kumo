import Foundation
import Testing

@Suite("Mega test runs")
struct MegaTestRunTests {
  @Test func runDatesOnlyParseRunFolderNames() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(MegaTestRun.date(fromRunID: MegaTestRun.runID(at: now, suffix: "run")) != nil)
    #expect(MegaTestRun.date(fromRunID: "2020-01-01T00-00-00Z-backup") != nil)
    #expect(MegaTestRun.date(fromRunID: "2020-01-01T00-00-00Z_backup") == nil)
    #expect(MegaTestRun.date(fromRunID: "2020-01-01T00-00-00Z") == nil)
    #expect(MegaTestRun.date(fromRunID: "not-a-run-folder") == nil)
  }
}
