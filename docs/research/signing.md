# Signing a File Provider without a paid developer account

Tested on 2026-10-15 on macOS 27 (Darwin 27.2), Xcode 27.0, with the spike in `spikes/fp-signing/`.

## Result

| Signature | Extension loads and hydrates | App-group container |
|---|---|---|
| Ad-hoc (`codesign -s -`) | Yes, after the user enables the domain | `containermanagerd` REJECTED: "Requestor's signature does not allow it to access a TCC-protected group container" |
| Personal Team `2W2K6387KJ`, "Apple Development" certificate, no provisioning profile | Yes, after the user enables the domain | APPROVED |

Kumo shares the MEGA session and cache between the host app and the extension through the app-group container, so every build is signed with the Personal Team identity. Apple's capability table lists App groups, App Sandbox, Hardened runtime and Keychain sharing as available to free "Apple Developer" accounts on macOS; FileProvider Testing Mode needs a paid membership (https://developer.apple.com/help/account/reference/supported-capabilities-macos).

## Details

- App-group identifiers start with the team ID: `2W2K6387KJ.group.<bundle-id>`. macOS approves that form from the signature alone, without a provisioning profile.
- `NSFileProviderManager.add(domain)` succeeds, but the domain stays disabled (`NSFileProviderErrorDomainDisabled`, -2011) until the user switches it on in System Settings > General > Login Items & Extensions > File Providers. No API enables it.
- The certificate `Apple Development: apple@ranokay.com` expires on 2027-04-06. Renew it in Xcode (free) and rebuild.
- Without a paid membership there is no Developer ID or notarization, so Kumo runs only on Macs the user builds it on.
