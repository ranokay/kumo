import Foundation
import KumoLogic
import Testing

@Suite("Panel status model")
struct StatusModelTests {
  @Test("PANEL-1: banners put errors before warnings, newest first within a level")
  func bannerOrder() {
    let account = panelAccount("one@example.com")
    let snapshot = StatusModel.snapshot(
      PanelInput(
        accounts: [account],
        banners: [
          banner(.warning, account: account.email, minute: 3, text: "warning newest"),
          banner(.error, account: account.email, minute: 1, text: "error older"),
          banner(.error, account: account.email, minute: 2, text: "error newest"),
        ],
        paused: false,
        selectedChip: .all,
        showAllBanners: false
      )
    )

    #expect(
      rendered(snapshot.banners).map(\.text) == [
        "error newest",
        "error older",
        "warning newest",
      ]
    )
  }

  @Test("PANEL-2: three banners show, the rest fold into Show N more")
  func bannerCapAndExpansion() {
    let account = panelAccount("one@example.com")
    let banners = (0..<5).map { index in
      banner(
        .warning,
        account: account.email,
        minute: index,
        text: "banner \(index)"
      )
    }
    let collapsed = StatusModel.snapshot(
      PanelInput(
        accounts: [account],
        banners: banners,
        paused: false,
        selectedChip: .all,
        showAllBanners: false
      )
    )
    #expect(rendered(collapsed.banners).count == 3)
    #expect(collapsed.banners.last == .showMore(count: 2))
    #expect(rendered(collapsed.banners).map(\.text) == ["banner 4", "banner 3", "banner 2"])

    let expanded = StatusModel.snapshot(
      PanelInput(
        accounts: [account],
        banners: banners,
        paused: false,
        selectedChip: .all,
        showAllBanners: true
      )
    )
    #expect(rendered(expanded.banners).count == 5)
    #expect(
      !expanded.banners.contains { row in
        if case .showMore = row { return true }
        return false
      })

    let exactlyThree = StatusModel.snapshot(
      PanelInput(
        accounts: [account],
        banners: Array(banners.prefix(3)),
        paused: false,
        selectedChip: .all,
        showAllBanners: false
      )
    )
    #expect(rendered(exactlyThree.banners).count == 3)
    #expect(exactlyThree.banners.count == 3)
  }

  @Test("PANEL-3: an Account chip keeps its banners and those that belong to no Account")
  func chipFilter() {
    let first = panelAccount("first@example.com")
    let second = panelAccount("second@example.com")
    let input = PanelInput(
      accounts: [first, second],
      banners: [
        banner(.error, account: first.email, minute: 1, text: "first"),
        banner(.error, account: second.email, minute: 2, text: "second"),
        banner(.error, account: nil, minute: 3, text: "everyone"),
      ],
      paused: false,
      selectedChip: .account(first.email),
      showAllBanners: false
    )

    #expect(
      rendered(StatusModel.snapshot(input).banners).map(\.text) == ["everyone", "first"]
    )

    var all = input
    all = PanelInput(
      accounts: input.accounts,
      banners: input.banners,
      paused: false,
      selectedChip: .all,
      showAllBanners: false
    )
    #expect(rendered(StatusModel.snapshot(all).banners).count == 3)
  }

  @Test("PANEL-4: a banner carries an email only when Kumo has several Accounts")
  func emailRule() {
    let first = panelAccount("first@example.com")
    let second = panelAccount("second@example.com")
    let banners = [
      banner(.error, account: first.email, minute: 1, text: "owned"),
      banner(.warning, account: nil, minute: 2, text: "everyone"),
    ]

    let several = StatusModel.snapshot(
      PanelInput(
        accounts: [first, second],
        banners: banners,
        paused: false,
        selectedChip: .all,
        showAllBanners: false
      )
    )
    #expect(rendered(several.banners).map(\.email) == [first.email, nil])

    let one = StatusModel.snapshot(
      PanelInput(
        accounts: [first],
        banners: banners,
        paused: false,
        selectedChip: .all,
        showAllBanners: false
      )
    )
    #expect(rendered(one.banners).map(\.email) == [nil, nil])
  }

  @Test("PANEL-5: the menu bar picks error, then warning, then the paused dot")
  func menuBarPrecedence() {
    let first = panelAccount("first@example.com")
    let error = banner(.error, account: first.email, minute: 1, text: "error")
    let warning = banner(.warning, account: first.email, minute: 2, text: "warning")

    #expect(snapshot(accounts: [first], banners: [warning, error], paused: true).menuBar == .error)
    #expect(snapshot(accounts: [first], banners: [warning], paused: true).menuBar == .warning)
    #expect(snapshot(accounts: [first], banners: [], paused: true).menuBar == .paused)
    #expect(snapshot(accounts: [first], banners: [], paused: false).menuBar == .normal)
    #expect(
      snapshot(accounts: [first], banners: [error], paused: false, selected: .account("other"))
        .menuBar == .error
    )
  }

  @Test("PANEL-6: chips list All and every Account, and the footer has a row for each")
  func chipsAndFooter() {
    let first = PanelAccount(
      email: "first@example.com",
      storage: MegaAccountDetails(storageUsed: 5, storageTotal: 10),
      storageState: .green
    )
    let second = PanelAccount(
      email: "second@example.com",
      storage: MegaAccountDetails(storageUsed: 9, storageTotal: 10),
      storageState: .orange
    )
    let panel = snapshot(
      accounts: [first, second],
      banners: [],
      paused: false,
      selected: .account(second.email)
    )

    #expect(panel.chips.map(\.title) == ["All", first.email, second.email])
    #expect(panel.chips.map(\.isSelected) == [false, false, true])
    #expect(panel.chips.first?.filter == .all)

    #expect(panel.footer.count == 2)
    #expect(panel.footer[0].storageUsed == 5)
    #expect(panel.footer[0].storageTotal == 10)
    #expect(panel.footer[0].fraction == 0.5)
    #expect(panel.footer[0].tone == .normal)
    #expect(panel.footer[1].tone == .warning)

    let red = PanelAccount(
      email: "red@example.com",
      storage: MegaAccountDetails(storageUsed: 11, storageTotal: 10),
      storageState: .red
    )
    let redSnapshot = snapshot(accounts: [red], banners: [], paused: false)
    #expect(redSnapshot.footer[0].fraction == 1)
    #expect(redSnapshot.footer[0].tone == .error)

    let paywall = PanelAccount(
      email: "paywall@example.com",
      storage: nil,
      storageState: .paywall
    )
    let paywallSnapshot = snapshot(accounts: [paywall], banners: [], paused: false)
    #expect(paywallSnapshot.footer[0].fraction == nil)
    #expect(paywallSnapshot.footer[0].tone == .error)
  }

  private func snapshot(
    accounts: [PanelAccount],
    banners: [PanelBanner],
    paused: Bool,
    selected: PanelFilter = .all
  ) -> PanelSnapshot {
    StatusModel.snapshot(
      PanelInput(
        accounts: accounts,
        banners: banners,
        paused: paused,
        selectedChip: selected,
        showAllBanners: false
      )
    )
  }

  private func panelAccount(
    _ email: String,
    used: Int64 = 1_000,
    total: Int64 = 10_000,
    state: MegaStorageState? = .green
  ) -> PanelAccount {
    PanelAccount(
      email: email,
      storage: MegaAccountDetails(storageUsed: used, storageTotal: total),
      storageState: state
    )
  }

  private func banner(
    _ level: BannerLevel,
    account: String?,
    minute: Int,
    text: String
  ) -> PanelBanner {
    PanelBanner(
      level: level,
      account: account,
      startTime: Date(timeIntervalSince1970: TimeInterval(minute * 60)),
      text: text,
      action: BannerAction(title: "Action", identifier: "action")
    )
  }

  private func rendered(_ rows: [PanelBannerRow]) -> [RenderedBanner] {
    rows.compactMap { row in
      if case .banner(let banner) = row { return banner }
      return nil
    }
  }
}
