import KumoLogic

extension AppRuntime {
  func signIn() {
    guard let service else {
      signInError = "Kumo could not reach its app group."
      return
    }
    let email = signInEmail.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !email.isEmpty, !signInPassword.isEmpty else {
      signInError = "Enter your MEGA email and password."
      return
    }

    isSigningIn = true
    signInError = nil
    progressText = "Signing in…"
    let password = signInPassword
    let logger = self.logger
    Task {
      do {
        let record = try await service.signIn(
          email: email,
          password: password,
          progress: progressHandler()
        )
        await finishSignIn(record, service: service)
      } catch {
        self.signInPassword = ""
        self.progressText = nil
        self.isSigningIn = false
        self.signInError = Self.message(for: error)
        logger.error(
          "app sign-in failed",
          .error(error)
        )
      }
    }
  }

  private func finishSignIn(_ record: AccountRecord, service: AccountService) async {
    accounts = service.accounts()
    watchPanelAccount(record)
    signInPassword = ""
    progressText = nil
    isSigningIn = false
    if await service.hasSignedInEngine() {
      appNap.begin()
    }
    status = "Signed in as \(record.email)"
    signInWindow?.close()
    signInWindow = nil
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
    progressText = nil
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
