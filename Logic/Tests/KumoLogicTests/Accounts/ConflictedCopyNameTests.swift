import Foundation
import Testing

@testable import KumoLogic

/// ADR-0005's Conflicted-copy name: local date and time, the extension kept,
/// and a taken name numbered inside the parentheses.
@Suite("Conflicted copy names")
struct ConflictedCopyNameTests {
  private let date = Date(timeIntervalSince1970: 1_792_506_720)  // 2026-10-20 14:32 UTC
  private let zone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current

  @Test("CONF-1: the name carries the local date and time and keeps the extension")
  func theNameKeepsTheExtension() {
    let name = ConflictedCopyName.make(
      original: "Budget.xlsx", at: date, timeZone: zone, isTaken: { _ in false })
    #expect(name == "Budget (Conflicted copy 2026-10-20 14.32).xlsx")
  }

  @Test("CONF-1: a name with no extension keeps its whole name")
  func aNameWithoutAnExtension() {
    let name = ConflictedCopyName.make(
      original: "Budget", at: date, timeZone: zone, isTaken: { _ in false })
    #expect(name == "Budget (Conflicted copy 2026-10-20 14.32)")
  }

  @Test("CONF-1: a taken name gets 2, then 3, inside the parentheses")
  func aTakenNameIsNumberedInside() {
    let single = ConflictedCopyName.make(
      original: "Budget.xlsx", at: date, timeZone: zone, isTaken: { _ in false })
    let two = ConflictedCopyName.make(
      original: "Budget.xlsx", at: date, timeZone: zone, isTaken: { $0 == single })
    #expect(two == "Budget (Conflicted copy 2026-10-20 14.32 2).xlsx")
    let three = ConflictedCopyName.make(
      original: "Budget.xlsx", at: date, timeZone: zone,
      isTaken: { $0 == single || $0 == two })
    #expect(three == "Budget (Conflicted copy 2026-10-20 14.32 3).xlsx")
  }

  @Test("CONF-1: the time is local, not UTC")
  func theTimeIsLocal() throws {
    let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
    let east = ConflictedCopyName.make(
      original: "notes.txt", at: date, timeZone: tokyo,
      isTaken: { _ in false })
    #expect(east == "notes (Conflicted copy 2026-10-20 23.32).txt")
  }
}
