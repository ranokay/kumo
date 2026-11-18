# MEGA's two-factor sign-in

What Kumo knows about signing in to an Account with two-factor authentication on, and what it could not verify. The mapping is in `MegaAdapter/MegaSDKAdapterMapping.swift`; the tests are `SDKTests/MegaSDKAdapterMappingTests.swift`, MEGA-23 and ACCOUNT-5 to ACCOUNT-7 in `docs/testing.md`.

## The call

- `multiFactorAuthLogin(email, password, pin, listener)` sends the same `us` request as `login`, with the pin in `mfa` (`include/megaapi.h:13014`, `src/commands.cpp:1808-1830`). `MegaRequest::TYPE_LOGIN` (`include/megaapi.h:5447`) carries the answer for both.
- Its doc names one failure: `API_ENOENT` for an email or password MEGA does not accept (`include/megaapi.h:12997-13014`).
- `API_EMFAREQUIRED = -26` is "multi-factor authentication required" (`include/megaapi.h:9261`).

## What the probe showed

On 2026-11-17, with `kumo-test-mega` (two-factor off) and the keychain's password, a probe called `multiFactorAuthLogin` with the dummy pin `000000` (`build/probe/two-factor-probe.cpp`, not committed):

```text
PROBE request_type=0 error_code=0 error=No error
PROBE session_opened=yes
PROBE session_length=80
PROBE request_type=13 error_code=0 error=No error
PROBE logout=answered
```

`request_type=0` is `TYPE_LOGIN` and `13` is `TYPE_LOGOUT`. MEGA **ignored the pin** because the Account has no two-factor, opened a Session, and the probe logged it out. Nothing on the Account was changed, and no token was printed.

So the probe proves the call path and nothing about a wrong code: an Account without two-factor never checks the pin. **The wrong-code half of the mapping is untested against MEGA**, because both test accounts have two-factor off and turning it on is a change to the accounts, not to this repository.

## The mapping

Decided by whether the call carried a code. Names and numbers are `include/megaapi.h:9222-9261`'s.

| MEGA's answer | No code sent | Code sent |
|---|---|---|
| `-26` `API_EMFAREQUIRED` | `.twoFactorRequired` | `.twoFactorCodeIncorrect` |
| `-5` `API_EFAILED` | `.mega(code: -5, …)`, as before | `.twoFactorCodeIncorrect` |
| `-8` `API_EEXPIRED` | `.mega(code: -8, …)`, as before | `.twoFactorCodeIncorrect` |
| `-9` `API_ENOENT` | `.invalidCredentials` | `.invalidCredentials` |
| `-2` `API_EARGS`, `-11` `API_EACCESS` | `.mega(code: …)`, as before | `.mega(code: …)`, as before |
| `-14` `API_EKEY` | `.invalidCredentials` | `.invalidCredentials` |
| `-15` `API_ESID` | `.sessionExpired` | `.sessionExpired` |

Why `-5` and `-8` join `-26` with a code: MEGA's clients are reported to treat `API_EFAILED` and `API_EEXPIRED` after a two-factor login as a refused code. This repository has not reproduced that. The one piece of MEGA's own code that points the same way is `megacli`'s `login_result`, which re-prompts for the code on `API_EMFAREQUIRED` even after one was sent (`examples/megacli/megacli.cpp:10193-10199`); it says nothing about `-5` or `-8`.

`-9` stays the wrong-password answer with or without a code, because the `multiFactorAuthLogin` doc names it for a bad email or password.

## Running the probe again

It lives in `build/probe/`, which git ignores, so recreate it from the source below when a test account has two-factor on, or when MEGA changes its answer. It is a program against `vendor/megasdk` (built by `scripts/build-mega-sdk.sh`), compiled the way `scripts/build-mega-sdk.sh`'s smoke test is:

```bash
cd "$(git rev-parse --show-toplevel)"
defines=$(sed -n 's/^KUMO_MEGASDK_DEFINES *= *//p' vendor/megasdk/kumo-megasdk.xcconfig)
frameworks=$(sed -n 's/^KUMO_MEGASDK_FRAMEWORKS *= *//p' vendor/megasdk/kumo-megasdk.xcconfig)
xcrun clang++ -std=c++17 -arch arm64 -mmacosx-version-min=26.0 \
  -I vendor/megasdk/libmegasdk.xcframework/macos-arm64/Headers $defines \
  build/probe/two-factor-probe.cpp \
  vendor/megasdk/libmegasdk.xcframework/macos-arm64/libmegasdk.a \
  vendor/megasdk/libmegathirdparty.xcframework/macos-arm64/libmegathirdparty.a \
  $frameworks -o build/probe/two-factor-probe
KUMO_PROBE_EMAIL=… KUMO_PROBE_PASSWORD=… KUMO_PROBE_PIN=000000 \
  KUMO_PROBE_CACHE="${TMPDIR}secrets-are-not-printed" ./build/probe/two-factor-probe
```

The probe's one job: call `multiFactorAuthLogin`, print `error_code`, `dumpSession`'s length, and `logout` when a Session opened.

```cpp
#include <megaapi.h>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <thread>

class ProbeListener : public mega::MegaRequestListener {
 public:
  void onRequestFinish(mega::MegaApi *, mega::MegaRequest *request,
                       mega::MegaError *error) override {
    printf("PROBE request_type=%d error_code=%d error=%s\n",
           static_cast<int>(request->getType()), error->getErrorCode(),
           error->getErrorString() ? error->getErrorString() : "-");
    fflush(stdout);
    if (request->getType() == mega::MegaRequest::TYPE_LOGIN) {
      signedIn = error->getErrorCode() == mega::MegaError::API_OK;
    }
    finished = true;
  }

  bool waitFor(std::chrono::seconds limit) {
    auto deadline = std::chrono::steady_clock::now() + limit;
    while (!finished && std::chrono::steady_clock::now() < deadline) {
      std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    bool done = finished;
    finished = false;
    return done;
  }

  std::atomic<bool> finished{false};
  std::atomic<bool> signedIn{false};
};

int main() {
  const char *email = getenv("KUMO_PROBE_EMAIL");
  const char *password = getenv("KUMO_PROBE_PASSWORD");
  const char *pin = getenv("KUMO_PROBE_PIN");
  const char *cache = getenv("KUMO_PROBE_CACHE");
  mega::MegaApi::setLogLevel(mega::MegaApi::LOG_LEVEL_WARNING);
  mega::MegaApi::setLogJSON(0);
  mega::MegaApi::setLogToConsole(false);
  mega::MegaApi api("", cache, "Kumo-two-factor-probe");
  api.setLogExtraForModules(false, false);
  auto *listener = new ProbeListener();
  api.multiFactorAuthLogin(email, password, pin, listener);
  if (!listener->waitFor(std::chrono::seconds(90))) return 3;
  printf("PROBE session_opened=%s\n", listener->signedIn ? "yes" : "no");
  if (listener->signedIn) {
    char *session = api.dumpSession();
    printf("PROBE session_length=%zu\n", session ? strlen(session) : 0);
    delete[] session;
    api.logout(listener);
    listener->waitFor(std::chrono::seconds(90));
  }
  delete listener;
  return 0;
}
```

A two-factor Account would answer the pin `000000` with the wrong-code answer. That run would settle the `-5`/`-8` rows, and the table above would name the answer it saw instead of MEGA's clients' reported behaviour.
