import Foundation

/// How loud a banner is. Errors outrank warnings everywhere in the panel.
public enum BannerLevel: Int, Sendable, Comparable, CaseIterable {
  case warning = 0
  case error = 1

  public static func < (lhs: BannerLevel, rhs: BannerLevel) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// One action a banner offers. The identifier is the app's way to find the
/// action later; the model only carries the label and the identifier.
public struct BannerAction: Sendable, Equatable {
  public let title: String
  public let identifier: String

  public init(title: String, identifier: String) {
    self.title = title
    self.identifier = identifier
  }
}

/// One banner the panel can show. A banner either belongs to one Account or to
/// Kumo as a whole, such as the Mac being offline.
public struct PanelBanner: Sendable, Equatable {
  public let level: BannerLevel
  /// The Account's email, or nil when no single Account owns the banner.
  public let account: String?
  public let startTime: Date
  public let text: String
  public let action: BannerAction?

  public init(
    level: BannerLevel,
    account: String?,
    startTime: Date,
    text: String,
    action: BannerAction? = nil
  ) {
    self.level = level
    self.account = account
    self.startTime = startTime
    self.text = text
    self.action = action
  }
}

/// One Account as the panel needs it: the email its chip and footer row show,
/// MEGA's storage figures, and the storage state MEGA reports.
public struct PanelAccount: Sendable, Equatable, Identifiable {
  public let email: String
  public let storage: MegaAccountDetails?
  public let storageState: MegaStorageState?

  public init(
    email: String,
    storage: MegaAccountDetails?,
    storageState: MegaStorageState?
  ) {
    self.email = email
    self.storage = storage
    self.storageState = storageState
  }

  /// The Account as the panel can show it before the engine has read storage,
  /// or after a failed resume. Its chip and footer row exist with the figures
  /// unknown.
  public init(record: AccountRecord) {
    self.init(email: record.email, storage: nil, storageState: nil)
  }

  public var id: String {
    email
  }
}

/// The panel's Account selection.
public enum PanelFilter: Sendable, Hashable {
  case all
  case account(String)
}

/// Everything the status model needs. The app collects Account values, the
/// Notifications history and the panel flags; it makes no decisions of its own.
public struct PanelInput: Sendable, Equatable {
  public let accounts: [PanelAccount]
  public let banners: [PanelBanner]
  public let notifications: [KumoNotification]
  public let paused: Bool
  public let selectedChip: PanelFilter
  public let showAllBanners: Bool

  public init(
    accounts: [PanelAccount],
    banners: [PanelBanner],
    notifications: [KumoNotification] = [],
    paused: Bool,
    selectedChip: PanelFilter,
    showAllBanners: Bool
  ) {
    self.accounts = accounts
    self.banners = banners
    self.notifications = notifications
    self.paused = paused
    self.selectedChip = selectedChip
    self.showAllBanners = showAllBanners
  }
}

/// One chip in the panel's header.
public struct PanelChip: Sendable, Equatable, Identifiable {
  public let filter: PanelFilter
  public let title: String
  public let isSelected: Bool

  public init(filter: PanelFilter, title: String, isSelected: Bool) {
    self.filter = filter
    self.title = title
    self.isSelected = isSelected
  }

  public var id: String {
    switch filter {
    case .all: return "all"
    case .account(let email): return email
    }
  }
}

/// A banner after filtering, ordering and the email rule.
public struct RenderedBanner: Sendable, Equatable {
  public let level: BannerLevel
  /// The Account's email, shown only when Kumo has several Accounts.
  public let email: String?
  public let startTime: Date
  public let text: String
  public let action: BannerAction?

  public init(
    level: BannerLevel,
    email: String?,
    startTime: Date,
    text: String,
    action: BannerAction?
  ) {
    self.level = level
    self.email = email
    self.startTime = startTime
    self.text = text
    self.action = action
  }
}

/// One row below the tabs: a banner or the row that expands the rest.
public enum PanelBannerRow: Sendable, Equatable {
  case banner(RenderedBanner)
  /// How many banners stay hidden until the row is pressed.
  case showMore(count: Int)
}

/// One Notifications tab line after the chip filter and the email rule.
public struct RenderedNotification: Sendable, Equatable {
  public let kind: KumoNotification.Kind
  /// The Account's email, shown only when Kumo has several Accounts.
  public let email: String?
  public let text: String
  public let date: Date

  public init(
    kind: KumoNotification.Kind,
    email: String?,
    text: String,
    date: Date
  ) {
    self.kind = kind
    self.email = email
    self.text = text
    self.date = date
  }
}

/// The storage bar's colour, derived from MEGA's own storage state.
public enum StorageTone: Sendable, Equatable {
  case normal
  case warning
  case error
}

/// One Account's footer row.
public struct PanelFooterRow: Sendable, Equatable, Identifiable {
  public let email: String
  public let storageUsed: Int64?
  public let storageTotal: Int64?
  /// The bar's fill, clamped to 0...1, or nil when MEGA has not answered.
  public let fraction: Double?
  public let tone: StorageTone

  public init(
    email: String,
    storageUsed: Int64?,
    storageTotal: Int64?,
    fraction: Double?,
    tone: StorageTone
  ) {
    self.email = email
    self.storageUsed = storageUsed
    self.storageTotal = storageTotal
    self.fraction = fraction
    self.tone = tone
  }

  public var id: String {
    email
  }
}

/// What the menu bar icon shows. Error outranks warning, which outranks the
/// grey paused dot (ADR-0014).
public enum MenuBarState: Sendable, Equatable {
  case normal
  case paused
  case warning
  case error
}

/// Everything one render of the panel needs.
public struct PanelSnapshot: Sendable, Equatable {
  public let chips: [PanelChip]
  public let banners: [PanelBannerRow]
  public let notifications: [RenderedNotification]
  public let footer: [PanelFooterRow]
  public let menuBar: MenuBarState

  public init(
    chips: [PanelChip],
    banners: [PanelBannerRow],
    notifications: [RenderedNotification] = [],
    footer: [PanelFooterRow],
    menuBar: MenuBarState
  ) {
    self.chips = chips
    self.banners = banners
    self.notifications = notifications
    self.footer = footer
    self.menuBar = menuBar
  }
}

/// Turns Accounts, banners and the panel's flags into what the views draw.
/// Every rule lives here; the views only render the result.
public enum StatusModel {
  public static func snapshot(_ input: PanelInput) -> PanelSnapshot {
    let selected = filteredBanners(input.banners, by: input.selectedChip)
    let ordered = order(selected)
    let shown = input.showAllBanners ? ordered : Array(ordered.prefix(3))
    let manyAccounts = input.accounts.count > 1

    var rows = shown.map { banner in
      PanelBannerRow.banner(
        RenderedBanner(
          level: banner.level,
          email: manyAccounts ? banner.account : nil,
          startTime: banner.startTime,
          text: banner.text,
          action: banner.action
        )
      )
    }
    let hidden = ordered.count - shown.count
    if hidden > 0 {
      rows.append(.showMore(count: hidden))
    }

    return PanelSnapshot(
      chips: chips(input.accounts, selected: input.selectedChip),
      banners: rows,
      notifications: notificationRows(
        input.notifications, filter: input.selectedChip, manyAccounts: manyAccounts),
      footer: input.accounts.map(footerRow),
      menuBar: menuBarState(banners: input.banners, paused: input.paused)
    )
  }

  private static func filteredBanners(
    _ banners: [PanelBanner],
    by filter: PanelFilter
  ) -> [PanelBanner] {
    switch filter {
    case .all:
      return banners
    case .account(let email):
      // Mac offline and MEGA unreachable when every Account is affected belong
      // to no single Account, so an Account's chip keeps them.
      return banners.filter { $0.account == nil || $0.account == email }
    }
  }

  private static func notificationRows(
    _ notifications: [KumoNotification],
    filter: PanelFilter,
    manyAccounts: Bool
  ) -> [RenderedNotification] {
    notifications
      .filter { notification in
        switch filter {
        case .all:
          return true
        case .account(let email):
          // A problem that belongs to no single Account, such as the Mac being
          // offline, stays under every chip.
          return notification.account == nil || notification.account == email
        }
      }
      .sorted { lhs, rhs in
        if lhs.date != rhs.date {
          return lhs.date > rhs.date
        }
        return lhs.text < rhs.text
      }
      .map { notification in
        RenderedNotification(
          kind: notification.kind,
          email: manyAccounts ? notification.account : nil,
          text: notification.text,
          date: notification.date
        )
      }
  }

  private static func order(_ banners: [PanelBanner]) -> [PanelBanner] {
    banners.sorted { lhs, rhs in
      if lhs.level != rhs.level {
        return lhs.level > rhs.level
      }
      if lhs.startTime != rhs.startTime {
        return lhs.startTime > rhs.startTime
      }
      return lhs.text < rhs.text
    }
  }

  private static func chips(_ accounts: [PanelAccount], selected: PanelFilter) -> [PanelChip] {
    [PanelChip(filter: .all, title: "All", isSelected: selected == .all)]
      + accounts.map { account in
        PanelChip(
          filter: .account(account.email),
          title: account.email,
          isSelected: selected == .account(account.email)
        )
      }
  }

  private static func footerRow(_ account: PanelAccount) -> PanelFooterRow {
    let used = account.storage?.storageUsed
    let total = account.storage?.storageTotal
    var fraction: Double?
    if let used, let total, total > 0 {
      fraction = min(max(Double(used) / Double(total), 0), 1)
    }
    return PanelFooterRow(
      email: account.email,
      storageUsed: used,
      storageTotal: total,
      fraction: fraction,
      tone: storageTone(account.storageState)
    )
  }

  private static func storageTone(_ state: MegaStorageState?) -> StorageTone {
    switch state {
    case .orange: return .warning
    case .red, .paywall: return .error
    case .green, nil: return .normal
    }
  }

  private static func menuBarState(banners: [PanelBanner], paused: Bool) -> MenuBarState {
    if banners.contains(where: { $0.level == .error }) { return .error }
    if banners.contains(where: { $0.level == .warning }) { return .warning }
    if paused { return .paused }
    return .normal
  }
}
