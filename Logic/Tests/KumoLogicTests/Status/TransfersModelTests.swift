import Foundation
import KumoLogic
import Testing

/// ADR-0012 and ADR-0013's Transfers rows, groups and history.
@Suite("Transfers model")
struct TransfersModelTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let day: TimeInterval = 24 * 60 * 60

  @Test("TRANSFER-2: live uploads show Uploading with Cancel")
  func liveUploadsShowUploadingWithCancel() {
    let snapshot = TransfersModel.snapshot(
      TransfersInput(
        live: [upload(name: "budget.csv", transferred: 10, total: 20)],
        failed: [],
        history: [],
        now: now
      ))
    #expect(snapshot.live.count == 1)
    #expect(snapshot.live.first?.state == .uploading)
    #expect(snapshot.live.first?.showsCancel == true)
    #expect(snapshot.failed.isEmpty)
  }

  @Test("TRANSFER-2: a Waiting record with no live transfer still shows a row")
  func aWaitingRecordWithoutATransferShowsARow() {
    let failure = FailedTransferInput(
      account: "one@example.com", item: "0000000000000001", name: "budget.csv",
      reason: "Storage full", code: .insufficientQuota, date: now)
    let snapshot = TransfersModel.snapshot(
      TransfersInput(live: [], failed: [failure], history: [], now: now))
    let row = try? #require(snapshot.live.first)
    #expect(snapshot.live.count == 1)
    #expect(row?.state == .waiting(reason: "Storage full"))
    #expect(row?.showsCancel == true)
    #expect(snapshot.failed.isEmpty, "a Waiting row became a Failed group")
    #expect(row?.reason == "Storage full")
  }

  @Test("TRANSFER-2: a known failure is Waiting with its reason and no Retry")
  func aKnownFailureIsWaitingWithItsReason() {
    let live = upload(name: "budget.csv")
    let failure = FailedTransferInput(
      account: "one@example.com",
      item: live.item,
      name: live.name,
      reason: "MEGA did not answer the change",
      code: .serverUnreachable,
      date: now
    )
    let snapshot = TransfersModel.snapshot(
      TransfersInput(live: [live], failed: [failure], history: [], now: now))
    let row = try? #require(snapshot.live.first)
    #expect(row?.state == .waiting(reason: "MEGA did not answer the change"))
    #expect(row?.showsCancel == true)
    #expect(snapshot.failed.isEmpty, "a waiting row became a Failed group")
  }

  @Test("TRANSFER-2: a cancelled Waiting record is Failed, not Waiting")
  func aCancelledWaitingRecordIsFailed() {
    let failure = FailedTransferInput(
      account: "one@example.com", item: "0000000000000001", name: "budget.csv",
      reason: "Upload cancelled", code: .insufficientQuota, cancelled: true, date: now)
    let snapshot = TransfersModel.snapshot(
      TransfersInput(live: [], failed: [failure], history: [], now: now))
    #expect(snapshot.live.isEmpty, "a cancelled row stayed Waiting")
    #expect(snapshot.failed.count == 1)
    #expect(snapshot.failed.first?.rows.first?.name == "budget.csv")
    #expect(snapshot.failed.first?.rows.first?.reason == "Upload cancelled")
  }

  @Test("TRANSFER-2: an upload failure leaves the item's download row alone")
  func anUploadFailureLeavesTheDownloadRowAlone() {
    let item = "0000000000000001"
    let download = LiveTransfer(
      account: "one@example.com",
      item: item,
      name: "budget.csv",
      direction: .download,
      transferred: 10,
      total: 20,
      state: .downloading
    )
    let failure = FailedTransferInput(
      account: "one@example.com", item: item, name: "budget.csv",
      reason: "Upload cancelled", code: .cannotSynchronize, date: now)
    let snapshot = TransfersModel.snapshot(
      TransfersInput(live: [download], failed: [failure], history: [], now: now))
    #expect(snapshot.live.count == 1)
    #expect(snapshot.live.first?.direction == .download)
    #expect(snapshot.live.first?.state == .downloading)
    #expect(snapshot.live.first?.showsCancel == true)
    #expect(snapshot.failed.count == 1)
  }

  @Test("TRANSFER-2: failed uploads group by Drive with one Retry each")
  func failedUploadsGroupByDrive() {
    let first = FailedTransferInput(
      account: "one@example.com", item: "0000000000000001", name: "budget.csv",
      reason: "Upload cancelled", code: .cannotSynchronize, date: now)
    let second = FailedTransferInput(
      account: "one@example.com", item: "0000000000000002", name: "notes.txt",
      reason: "Upload cancelled", code: .cannotSynchronize, date: now.addingTimeInterval(1))
    let other = FailedTransferInput(
      account: "two@example.com", item: "0000000000000003", name: "photo.jpg",
      reason: "MEGA refused the request", code: .cannotSynchronize, date: now)

    let snapshot = TransfersModel.snapshot(
      TransfersInput(live: [], failed: [first, second, other], history: [], now: now))
    #expect(snapshot.failed.count == 2)
    let one = try? #require(snapshot.failed.first)
    #expect(one?.account == "one@example.com")
    #expect(one?.rows.map(\.name) == ["budget.csv", "notes.txt"])
    #expect(one?.rows.allSatisfy { $0.showsCancel == false } == true)
    let two = try? #require(snapshot.failed.last)
    #expect(two?.account == "two@example.com")
    #expect(two?.rows.count == 1)
  }

  @Test("TRANSFER-2: an unresolved Failed row outlives the 24-hour history")
  func anUnresolvedRowOutlivesTheHistory() {
    let old = now.addingTimeInterval(-3 * day)
    let failure = FailedTransferInput(
      account: "one@example.com", item: "0000000000000001", name: "budget.csv",
      reason: "MEGA refused the request", code: .cannotSynchronize, date: old)
    let snapshot = TransfersModel.snapshot(
      TransfersInput(live: [], failed: [failure], history: [], now: now))
    #expect(snapshot.failed.count == 1)
    #expect(snapshot.failed.first?.rows.count == 1)
  }

  @Test("TRANSFER-2: the history keeps the last 24 hours, newest first")
  func theHistoryKeepsTheLastDay() {
    let history = [
      historyRow(name: "old.bin", outcome: .finished, date: now.addingTimeInterval(-2 * day)),
      historyRow(name: "cancelled.bin", outcome: .cancelled, date: now.addingTimeInterval(-60)),
      historyRow(name: "finished.bin", outcome: .finished, date: now.addingTimeInterval(-30)),
    ]
    let snapshot = TransfersModel.snapshot(
      TransfersInput(live: [], failed: [], history: history, now: now))
    #expect(snapshot.history.map(\.name) == ["finished.bin", "cancelled.bin"])
    #expect(snapshot.history.last?.outcome == .cancelled)
  }

  @Test("TRANSFER-3: the chips filter live, failed and history rows by Account")
  func theChipsFilterEveryList() {
    let one = upload(account: "one@example.com", name: "one.txt")
    let two = upload(account: "two@example.com", name: "two.txt")
    let failed = FailedTransferInput(
      account: "two@example.com", item: "0000000000000002", name: "two.txt",
      reason: "Upload cancelled", code: .cannotSynchronize, date: now)
    let history = [
      historyRow(account: "one@example.com", name: "one.bin", outcome: .finished, date: now),
      historyRow(account: "two@example.com", name: "two.bin", outcome: .cancelled, date: now),
    ]
    let snapshot = TransfersModel.snapshot(
      TransfersInput(
        live: [one, two], failed: [failed], history: history,
        selected: .account("one@example.com"), now: now))
    #expect(snapshot.live.map(\.name) == ["one.txt"])
    #expect(snapshot.failed.isEmpty)
    #expect(snapshot.history.map(\.name) == ["one.bin"])
  }

  @Test("TRANSFER-5: a kept download has no Cancel")
  func aKeptDownloadHasNoCancel() {
    let kept = LiveTransfer(
      account: "one@example.com",
      item: "0000000000000003",
      name: "video.mov",
      direction: .download,
      transferred: 10,
      total: 100,
      state: .downloading,
      keepsDownloaded: true
    )
    let opened = LiveTransfer(
      account: "one@example.com",
      item: "0000000000000004",
      name: "photo.jpg",
      direction: .download,
      transferred: 10,
      total: 20,
      state: .downloading
    )
    let snapshot = TransfersModel.snapshot(
      TransfersInput(live: [kept, opened], failed: [], history: [], now: now))
    let rows = Dictionary(uniqueKeysWithValues: snapshot.live.map { ($0.name, $0) })
    #expect(rows["video.mov"]?.showsCancel == false)
    #expect(rows["photo.jpg"]?.showsCancel == true)
  }

  @Test("TRANSFER-3: a streaming row has no Cancel")
  func aStreamingRowHasNoCancel() {
    let stream = LiveTransfer(
      account: "one@example.com",
      item: "0000000000000005",
      name: "large.mp4",
      direction: .stream,
      transferred: 10,
      total: 100,
      state: .streaming
    )
    let snapshot = TransfersModel.snapshot(
      TransfersInput(live: [stream], failed: [], history: [], now: now))
    #expect(snapshot.live.first?.showsCancel == false)
  }

  private func upload(
    account: String? = "one@example.com",
    name: String,
    transferred: Int64 = 0,
    total: Int64 = 0
  ) -> LiveTransfer {
    LiveTransfer(
      account: account,
      item: String(format: "%016llx", UInt64(abs(name.hashValue))),
      name: name,
      direction: .upload,
      transferred: transferred,
      total: total,
      state: .uploading
    )
  }

  private func historyRow(
    account: String? = "one@example.com",
    name: String,
    outcome: TransferHistoryOutcome,
    date: Date
  ) -> TransferHistoryRow {
    TransferHistoryRow(
      account: account,
      item: "0000000000000000",
      name: name,
      direction: .download,
      outcome: outcome,
      date: date
    )
  }
}
