import KumoLogic
import SwiftUI

enum PanelTab: Hashable {
  case transfers
  case notifications
}

/// Kumo's menu-bar panel. It renders the status model's snapshot and asks the
/// runtime to act; it holds no status rules of its own.
struct PanelView: View {
  @ObservedObject var runtime: AppRuntime

  var body: some View {
    let snapshot = runtime.panelSnapshot
    VStack(spacing: 0) {
      header(snapshot)
      Divider()
      if snapshot.footer.isEmpty {
        Button("Sign In…") {
          runtime.showSignInWindow()
        }
        .buttonStyle(.borderedProminent)
        .padding(16)
        .frame(maxWidth: .infinity)
      }
      if !snapshot.banners.isEmpty {
        banners(snapshot)
      }
      tabs(snapshot)
      Divider()
      footer(snapshot)
    }
    .frame(width: 380)
  }

  private func header(_ snapshot: PanelSnapshot) -> some View {
    HStack(spacing: 6) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 5) {
          ForEach(snapshot.chips) { chip in
            Button {
              runtime.selectedChip = chip.filter
            } label: {
              Text(chip.title)
                .font(.caption)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                  Capsule().fill(chip.isSelected ? Color.accentColor : Color.primary.opacity(0.08))
                )
                .foregroundStyle(chip.isSelected ? Color.white : Color.primary)
            }
            .buttonStyle(.plain)
          }
        }
      }
      Menu {
        Button("Transfers…") {
          runtime.showTransfersWindow()
        }
        Button("Settings…") {
          runtime.showSettingsWindow()
        }
        Button("Quit \(runtime.displayName)") {
          runtime.confirmQuit()
        }
      } label: {
        Image(systemName: "gearshape")
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .accessibilityLabel(Text("Kumo settings"))
    }
    .padding(10)
  }

  private func banners(_ snapshot: PanelSnapshot) -> some View {
    VStack(spacing: 6) {
      ForEach(Array(snapshot.banners.enumerated()), id: \.offset) { _, row in
        switch row {
        case .banner(let banner):
          bannerView(banner)
        case .showMore(let count):
          Button("Show \(count) more") {
            runtime.showAllBanners = true
          }
          .buttonStyle(.link)
          .font(.caption)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .padding(.horizontal, 10)
    .padding(.bottom, 8)
  }

  private func bannerView(_ banner: RenderedBanner) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if let email = banner.email {
        Text(email)
          .font(.caption.weight(.semibold))
      }
      Text(banner.text)
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
      if let action = banner.action {
        Button(action.title) {
          runtime.performBannerAction(action)
        }
        .font(.caption)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(8)
    .background(
      RoundedRectangle(cornerRadius: 8)
        .fill(banner.level == .error ? Color.red.opacity(0.12) : Color.orange.opacity(0.14))
    )
  }

  private func tabs(_ snapshot: PanelSnapshot) -> some View {
    VStack(spacing: 0) {
      Picker("", selection: $runtime.panelTab) {
        Text("Transfers").tag(PanelTab.transfers)
        Text("Notifications").tag(PanelTab.notifications)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      switch runtime.panelTab {
      case .transfers:
        TransfersTabView(runtime: runtime, selected: runtime.selectedChip)
      case .notifications:
        notifications(snapshot.notifications)
      }
    }
  }

  /// The Notifications history. Every line, its Account and its time come from
  /// the status model's snapshot; the view applies no rules.
  private func notifications(_ rows: [RenderedNotification]) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 8) {
        if rows.isEmpty {
          Text("Nothing yet.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          VStack(alignment: .leading, spacing: 2) {
            if let email = row.email {
              Text(email)
                .font(.caption.weight(.semibold))
            }
            Text(row.text)
              .font(.callout)
              .fixedSize(horizontal: false, vertical: true)
            Text(row.date, format: .dateTime.month().day().hour().minute())
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
    }
    .frame(height: 120)
  }

  private func footer(_ snapshot: PanelSnapshot) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(snapshot.footer) { row in
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text(row.email)
              .font(.callout)
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: 4)
            Button("Open in Finder") {
              runtime.openInFinder(email: row.email)
            }
            Button("Open on mega.nz") {
              runtime.openOnMegaNZ()
            }
          }
          if let fraction = row.fraction, let used = row.storageUsed, let total = row.storageTotal {
            ProgressView(value: fraction)
              .progressViewStyle(.linear)
              .tint(tint(for: row.tone))
            Text("\(Self.size(used)) of \(Self.size(total)) used")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            Text("Storage unavailable")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
    }
    .buttonStyle(.link)
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.quaternary.opacity(0.25))
  }

  private func tint(for tone: StorageTone) -> Color {
    switch tone {
    case .normal: return .accentColor
    case .warning: return .orange
    case .error: return .red
    }
  }

  private static func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }
}
