import KumoLogic
import KumoMegaFake
import Testing

/// The shared contract suite, run against the in-memory fake for each test
/// Account's fixture.
@Suite("Fake MEGA contract")
struct FakeMegaContractTests {
  @Test(arguments: MegaFixtures.all)
  func resumedUploadsStartEmpty(fixture: MegaFixture) async {
    await MegaContract.resumedUploadsStartEmpty(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func signInRefusesWrongPassword(fixture: MegaFixture) async {
    await MegaContract.signInRefusesWrongPassword(context(for: fixture))
  }

  /// MEGA-23: the fake's two-factor Account needs its code. The SDK suite has
  /// no row for it: both test accounts have two-factor off, and turning it on
  /// is a change to the accounts, not the repository
  /// (`docs/research/mega-two-factor.md`).
  @Test func aTwoFactorAccountNeedsItsCode() async {
    let fixture = MegaFixtures.firstAccount
    let code = "481516"
    let server = FakeMegaServer(
      accounts: [
        FakeMegaAccount(
          fixture: fixture,
          password: MegaFixtures.fakePassword,
          twoFactorCode: code
        )
      ])
    await MegaContract.twoFactorSignIn(
      context(for: fixture, server: server),
      code: code,
      wrongCode: "000000"
    )
  }

  @Test(arguments: MegaFixtures.all)
  func sessionResumesUntilLogout(fixture: MegaFixture) async {
    await MegaContract.sessionResumesUntilLogout(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func fetchReportsProgressAndReadsTree(fixture: MegaFixture) async {
    await MegaContract.fetchReportsProgressAndReadsTree(context(for: fixture))
  }

  /// MEGA-24: startStreaming reads.
  @Test(arguments: MegaFixtures.all)
  func streamsRanges(fixture: MegaFixture) async {
    await MegaContract.streamsRanges(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func accountDetails(fixture: MegaFixture) async {
    await MegaContract.accountDetails(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func accountStorage(fixture: MegaFixture) async {
    await MegaContract.accountStorage(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func accountStorageIsGreen(fixture: MegaFixture) async {
    await MegaContract.accountStorageIsGreen(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func readsRequireFetch(fixture: MegaFixture) async {
    await MegaContract.readsRequireFetch(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func foldersAreCreatedAndRemovedForGood(fixture: MegaFixture) async {
    await MegaContract.foldersAreCreatedAndRemovedForGood(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func runFolderLifecycle(fixture: MegaFixture) async {
    await MegaContract.runFolderLifecycle(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func changeFeedReportsAddsRenamesMovesAndRemovals(fixture: MegaFixture) async {
    await MegaContract.changeFeedReportsAddsRenamesMovesAndRemovals(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func catchUpBringsInChanges(fixture: MegaFixture) async {
    await MegaContract.catchUpBringsInChanges(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func reloadRereadsTheTree(fixture: MegaFixture) async {
    await MegaContract.reloadRereadsTheTree(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func renamesAndMovesKeepTheHandle(fixture: MegaFixture) async {
    await MegaContract.renamesAndMovesKeepTheHandle(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func theRubbishBinIsTheTrash(fixture: MegaFixture) async {
    await MegaContract.theRubbishBinIsTheTrash(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func newVersionFromElsewhere(fixture: MegaFixture) async {
    await MegaContract.newVersionFromElsewhere(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func versionsAreListedCurrentFirst(fixture: MegaFixture) async {
    await MegaContract.versionsAreListedCurrentFirst(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func uploadsANewFile(fixture: MegaFixture) async {
    await MegaContract.uploadsANewFile(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func uploadsANewVersion(fixture: MegaFixture) async {
    await MegaContract.uploadsANewVersion(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func aServerSideCopyVersionsOrCreates(fixture: MegaFixture) async {
    await MegaContract.aServerSideCopyVersionsOrCreates(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func uploadsANewFolder(fixture: MegaFixture) async {
    await MegaContract.uploadsANewFolder(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func listsNamesThatClashOnTheMac(fixture: MegaFixture) async {
    await MegaContract.listsNamesThatClashOnTheMac(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func aClashVersionGoesToItsMember(fixture: MegaFixture) async {
    await MegaContract.aClashVersionGoesToItsMember(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func aRenamedSaveLandsOnItsOwnFile(fixture: MegaFixture) async {
    await MegaContract.aRenamedSaveLandsOnItsOwnFile(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func downloadsBytesAndProgress(fixture: MegaFixture) async {
    await MegaContract.downloadsBytesAndProgress(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func downloadCancels(fixture: MegaFixture) async {
    await MegaContract.downloadCancels(context(for: fixture))
  }

  @Test(arguments: MegaFixtures.all)
  func fetchesImages(fixture: MegaFixture) async {
    await MegaContract.fetchesImages(context(for: fixture))
  }

  private func context(for fixture: MegaFixture) -> MegaContractContext {
    context(
      for: fixture,
      server: FakeMegaServer(
        accounts: [FakeMegaAccount(fixture: fixture, password: MegaFixtures.fakePassword)]
      )
    )
  }

  private func context(for fixture: MegaFixture, server: FakeMegaServer) -> MegaContractContext {
    MegaContractContext(
      fixture: fixture,
      credentials: MegaCredentials(
        email: fixture.account.email, password: MegaFixtures.fakePassword),
      makeMega: { FakeMega(server: server) }
    )
  }
}
