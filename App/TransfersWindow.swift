import AppKit
import KumoLogic
import SwiftUI

/// The Transfers window: in-progress transfers, failed uploads with one Retry
/// per Drive, and the last 24 hours, filtered by Account (ADR-0012, ADR-0013).
@MainActor
final class TransfersWindowController: NSWindowController {
  init(runtime: AppRuntime) {
    let hosting = NSHostingController(rootView: TransfersWindowView(runtime: runtime))
    let window = NSWindow(contentViewController: hosting)
    window.title = "Transfers"
    window.styleMask = [.titled, .closable, .resizable]
    window.isReleasedWhenClosed = false
    window.setContentSize(NSSize(width: 560, height: 520))
    window.center()
    super.init(window: window)
  }

  func show() {
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  required init?(coder _: NSCoder) {
    nil
  }
}

struct TransfersWindowView: View {
  @ObservedObject var runtime: AppRuntime
  @State private var filter: PanelFilter = .all

  var body: some View {
    let snapshot = runtime.transfersSnapshot(selected: filter)
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Picker("Account:", selection: $filter) {
          Text("All").tag(PanelFilter.all)
          ForEach(runtime.accounts, id: \.domainIdentifier) { record in
            Text(record.email).tag(PanelFilter.account(record.email))
          }
        }
        .pickerStyle(.menu)
        .frame(maxWidth: 260, alignment: .leading)
        Spacer()
      }
      .padding(12)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if snapshot.isEmpty {
            Text("No transfers.")
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          TransferSection(title: "In Progress", rows: snapshot.live, runtime: runtime)
          FailedSection(groups: snapshot.failed, runtime: runtime)
          HistorySection(rows: snapshot.history)
        }
        .padding(12)
      }
    }
    .frame(minWidth: 500, minHeight: 420)
    .accessibilityIdentifier("Transfers")
    .onAppear { runtime.beginTransfersRefresh() }
    .onDisappear { runtime.endTransfersRefresh() }
  }
}

/// The panel's Transfers tab: live transfers with Cancel, no history.
struct TransfersTabView: View {
  @ObservedObject var runtime: AppRuntime
  let selected: PanelFilter

  var body: some View {
    let snapshot = runtime.transfersSnapshot(selected: selected)
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        if snapshot.live.isEmpty {
          Text("No transfers.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(snapshot.live) { row in
          TransferRowView(row: row, runtime: runtime, compact: true)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
    }
    .frame(height: 140)
    .onAppear { runtime.beginTransfersRefresh() }
    .onDisappear { runtime.endTransfersRefresh() }
  }
}

struct TransferSection: View {
  let title: String
  let rows: [TransferRow]
  @ObservedObject var runtime: AppRuntime

  var body: some View {
    if !rows.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Text(title)
          .font(.headline)
        ForEach(rows) { row in
          TransferRowView(row: row, runtime: runtime, compact: false)
        }
      }
    }
  }
}

struct FailedSection: View {
  let groups: [FailedTransferGroup]
  @ObservedObject var runtime: AppRuntime

  var body: some View {
    if !groups.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Text("Failed")
          .font(.headline)
        ForEach(groups) { group in
          FailedGroupView(group: group, runtime: runtime, compact: false)
        }
      }
    }
  }
}

struct HistorySection: View {
  let rows: [TransferHistoryRow]

  var body: some View {
    if !rows.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Text("Last 24 Hours")
          .font(.headline)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          HStack(spacing: 6) {
            Text(row.name)
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: 6)
            Text(row.outcome == .cancelled ? "Cancelled" : "Finished")
              .font(.caption)
              .foregroundStyle(row.outcome == .cancelled ? .orange : .secondary)
            Text(row.date, format: .dateTime.hour().minute())
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }
}

struct TransferRowView: View {
  let row: TransferRow
  @ObservedObject var runtime: AppRuntime
  let compact: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        Text(row.name)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 6)
        Text(stateText)
          .font(.caption)
          .foregroundStyle(.secondary)
        if row.showsCancel {
          Button("Cancel") {
            runtime.cancelTransfer(row)
          }
          .buttonStyle(.link)
          .accessibilityIdentifier("transfer.cancel.\(row.item)")
        }
      }
      if !compact, row.total > 0 {
        ProgressView(value: Double(row.transferred), total: Double(row.total))
          .progressViewStyle(.linear)
      }
      if !compact, let email = row.account, runtime.accounts.count > 1 {
        Text(email)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var stateText: String {
    switch row.state {
    case .uploading: return "Uploading"
    case .downloading: return "Downloading"
    // A stream has no total, so the row carries the MB fetched instead of a
    // progress bar, and no Cancel (ADR-0018).
    case .streaming:
      let fetched = ByteCountFormatter.string(
        fromByteCount: row.transferred, countStyle: .file)
      return "Streaming · \(fetched)"
    case .waiting(let reason): return reason
    }
  }
}

struct FailedGroupView: View {
  let group: FailedTransferGroup
  @ObservedObject var runtime: AppRuntime
  let compact: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Text(group.label)
          .font(compact ? .caption.weight(.semibold) : .body.weight(.semibold))
          .lineLimit(1)
        Spacer(minLength: 6)
        Button("Retry") {
          runtime.retryFailedTransfers(account: group.account)
        }
        .buttonStyle(.link)
        .accessibilityIdentifier("transfer.retry.\(group.id)")
      }
      ForEach(group.rows) { row in
        VStack(alignment: .leading, spacing: 1) {
          Text(row.name)
            .lineLimit(1)
            .truncationMode(.middle)
          Text(row.reason ?? group.reason)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(6)
    .background(
      RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.08))
    )
  }
}
