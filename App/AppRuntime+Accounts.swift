import KumoLogic

extension AppRuntime {
  /// The window's Sign In button in the credentials step.
  func signIn() {
    guard !isSignInInFlight else { return }
    guard let attempt = signInForm.beginSignIn() else { return }
    perform(attempt)
  }

  /// The window's Sign In button in the code step. The credentials MEGA needs
  /// again come from the form; the window never asks for them a second time.
  func submitSignInCode() {
    guard !isSignInInFlight else { return }
    guard let attempt = signInForm.beginCodeSignIn() else { return }
    perform(attempt)
  }

  private func perform(_ attempt: SignInForm.Attempt) {
    guard let service else {
      signInForm.fail("Kumo could not reach its app group.")
      return
    }
    let number = signInForm.attemptNumber
    let logger = self.logger
    isSignInInFlight = true
    Task {
      defer { isSignInInFlight = false }
      do {
        let record = try await service.signIn(
          email: attempt.email,
          password: attempt.password,
          code: attempt.code,
          progress: progressHandler(attemptNumber: number)
        )
        // The engine has already signed the Account in, so the app applies the
        // record even when the window closed while the call ran. Only the form
        // and the window belong to the attempt.
        await finishSignIn(record, service: service, attemptNumber: number)
      } catch {
        guard signInForm.isCurrent(attemptNumber: number) else { return }
        if attempt.code == nil, case MegaError.twoFactorRequired = error {
          // MEGA wants its code: keep the credentials the retry needs and ask
          // for the code alone.
          signInForm.askForCode(attemptNumber: number)
          logger.info("app sign-in needs MEGA's two-factor code")
        } else if attempt.code != nil, case MegaError.invalidCredentials = error {
          // The code step has no email or password to correct, so the window
          // asks for them again instead of retrying the same refused pair.
          signInForm.askForCredentials(Self.message(for: error), attemptNumber: number)
          logger.error(
            "app sign-in failed",
            .error(error)
          )
        } else {
          signInForm.fail(Self.message(for: error), attemptNumber: number)
          logger.error(
            "app sign-in failed",
            .error(error)
          )
        }
      }
    }
  }

  private func finishSignIn(
    _ record: AccountRecord,
    service: AccountService,
    attemptNumber: UInt64
  ) async {
    accounts = service.accounts()
    watchPanelAccount(record)
    // The engine has signed the Account in either way. Only the attempt that is
    // still the form's own may clear it and close the window; a result that
    // lands after the window reopened must not disturb the newer attempt.
    if signInForm.isCurrent(attemptNumber: attemptNumber) {
      signInForm.reset()
      signInWindow?.close()
      signInWindow = nil
    }
    if await service.hasSignedInEngine() {
      appNap.begin()
    }
    status = "Signed in as \(record.email)"
    let storeURL = service.variant.storeURL(forDomain: record.domainIdentifier)
    let items = (try? ItemStoreReader(url: storeURL).itemCount()) ?? -1
    logger.info(
      "app signed in",
      .email(record.email),
      .identifier(record.domainIdentifier),
      .count(items)
    )
  }

  func resumeAccounts() async {
    guard let service else { return }
    var resumed = 0
    var failed = 0
    for record in accounts {
      do {
        try await service.resume(record, progress: progressHandler())
        watchPanelAccount(record)
        resumed += 1
        logger.info(
          "app resumed an Account",
          .identifier(record.domainIdentifier),
          .userHandle(record.userHandle)
        )
      } catch {
        failed += 1
        logger.error(
          "app resume failed",
          .identifier(record.domainIdentifier),
          .error(error)
        )
      }
    }
    if await service.hasSignedInEngine() {
      appNap.begin()
    }
    status =
      failed == 0
      ? "Signed in to \(resumed) Account(s)"
      : "\(resumed) Account(s) signed in, \(failed) could not resume"
  }

  /// The engine owns the Account's panel value; the app only keeps the latest
  /// one and follows the stream after sign-in or resume.
  func watchPanelAccount(_ record: AccountRecord) {
    panelAccountTasks[record.domainIdentifier]?.cancel()
    let service = self.service
    panelAccountTasks[record.domainIdentifier] = Task { [weak self] in
      guard let service else { return }
      if let account = await service.panelAccount(for: record) {
        self?.panelAccounts[record.domainIdentifier] = account
      }
      for await account in service.panelAccountChanges(for: record) {
        self?.panelAccounts[record.domainIdentifier] = account
      }
    }
  }
}
