import Testing

/// The shared contract suite, run against the SDK adapter and both test
/// accounts. This is the same `MegaContract` the logic tests run against the
/// fake, so the fake cannot drift from MEGA.
@Suite("SDK MEGA contract")
struct MegaSDKContractTests {
  @Test(arguments: TestAccount.all)
  func resumedUploadsStartEmpty(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.resumedUploadsStartEmpty(context)
  }

  @Test(arguments: TestAccount.all)
  func signInRefusesWrongPassword(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.signInRefusesWrongPassword(context)
  }

  @Test(arguments: TestAccount.all)
  func sessionResumesUntilLogout(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.sessionResumesUntilLogout(context)
  }

  @Test(arguments: TestAccount.all)
  func fetchReportsProgressAndReadsTree(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.fetchReportsProgressAndReadsTree(context)
  }

  /// MEGA-24: startStreaming reads.
  @Test(arguments: TestAccount.all)
  func streamsRanges(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.streamsRanges(context)
  }

  @Test(arguments: TestAccount.all)
  func accountDetails(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.accountDetails(context)
  }

  @Test(arguments: TestAccount.all)
  func accountStorage(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.accountStorage(context)
  }

  @Test(arguments: TestAccount.all)
  func accountStorageIsGreen(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.accountStorageIsGreen(context)
  }

  @Test(arguments: TestAccount.all)
  func readsRequireFetch(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.readsRequireFetch(context)
  }

  @Test(arguments: TestAccount.all)
  func foldersAreCreatedAndRemovedForGood(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.foldersAreCreatedAndRemovedForGood(context)
  }

  @Test(arguments: TestAccount.all)
  func runFolderLifecycle(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.runFolderLifecycle(context)
  }

  @Test(arguments: TestAccount.all)
  func changeFeedReportsAddsRenamesMovesAndRemovals(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.changeFeedReportsAddsRenamesMovesAndRemovals(context)
  }

  @Test(arguments: TestAccount.all)
  func catchUpBringsInChanges(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.catchUpBringsInChanges(context)
  }

  @Test(arguments: TestAccount.all)
  func reloadRereadsTheTree(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.reloadRereadsTheTree(context)
  }

  @Test(arguments: TestAccount.all)
  func renamesAndMovesKeepTheHandle(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.renamesAndMovesKeepTheHandle(context)
  }

  @Test(arguments: TestAccount.all)
  func theRubbishBinIsTheTrash(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.theRubbishBinIsTheTrash(context)
  }

  @Test(arguments: TestAccount.all)
  func newVersionFromElsewhere(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.newVersionFromElsewhere(context)
  }

  @Test(arguments: TestAccount.all)
  func versionsAreListedCurrentFirst(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.versionsAreListedCurrentFirst(context)
  }

  @Test(arguments: TestAccount.all)
  func uploadsANewFile(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.uploadsANewFile(context)
  }

  @Test(arguments: TestAccount.all)
  func uploadsANewVersion(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.uploadsANewVersion(context)
  }

  @Test(arguments: TestAccount.all)
  func aServerSideCopyVersionsOrCreates(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.aServerSideCopyVersionsOrCreates(context)
  }

  @Test(arguments: TestAccount.all)
  func uploadsANewFolder(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.uploadsANewFolder(context)
  }

  @Test(arguments: TestAccount.all)
  func listsNamesThatClashOnTheMac(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.listsNamesThatClashOnTheMac(context)
  }

  @Test(arguments: TestAccount.all)
  func aClashVersionGoesToItsMember(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.aClashVersionGoesToItsMember(context)
  }

  @Test(arguments: TestAccount.all)
  func aRenamedSaveLandsOnItsOwnFile(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.aRenamedSaveLandsOnItsOwnFile(context)
  }

  @Test(arguments: TestAccount.all)
  func downloadsBytesAndProgress(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.downloadsBytesAndProgress(context)
  }

  @Test(arguments: TestAccount.all)
  func downloadCancels(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.downloadCancels(context)
  }

  @Test(arguments: TestAccount.all)
  func fetchesImages(account: TestAccount) async throws {
    let (context, directory) = try context(for: account)
    defer { directory.remove() }
    await MegaContract.fetchesImages(context)
  }

  private func context(for account: TestAccount) throws -> (MegaContractContext, TemporaryDirectory)
  {
    let credentials = try account.credentials()
    let directory = try TemporaryDirectory()
    return (.sdk(account: account, credentials: credentials, directory: directory), directory)
  }
}
