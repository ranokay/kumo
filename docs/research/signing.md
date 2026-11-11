# Signing a File Provider without a paid developer account

Tested on 2026-10-15 on macOS 27 (Darwin 27.2), Xcode 27.0, with the spike in `spikes/fp-signing/` at the tag `archive/spikes`.

## Result

| Signature | Extension loads and hydrates | App-group container |
|---|---|---|
| Ad-hoc (`codesign -s -`) | Yes, after the user enables the domain | `containermanagerd` REJECTED: "Requestor's signature does not allow it to access a TCC-protected group container" |
| Personal Team `2W2K6387KJ`, "Apple Development" certificate, no provisioning profile | Yes, after the user enables the domain | APPROVED |

Kumo's app and extension share the item stores, the socket and the staging folder through the app-group container, so every build is signed with the Personal Team identity. Apple's capability table lists App groups, App Sandbox, Hardened runtime and Keychain sharing as available to free "Apple Developer" accounts on macOS; FileProvider Testing Mode needs a paid membership (https://developer.apple.com/help/account/reference/supported-capabilities-macos).

## Details

- App-group identifiers start with the team ID: `2W2K6387KJ.group.<bundle-id>`. macOS approves that form from the signature alone, without a provisioning profile.
- `NSFileProviderManager.add(domain)` succeeds, but the domain stays disabled (`NSFileProviderErrorDomainDisabled`, -2011) until the user turns it on, in System Settings > General > Login Items & Extensions > File Providers or with the Enable button Finder shows in the Drive's windows. No API enables it. Once one domain is on, later domains arrive enabled (`docs/research/drive-labels.md`, `docs/research/fp-switched-off.md`).
- The certificate `Apple Development: apple@ranokay.com` expires on 2027-04-06. Renew it in Xcode (free) and rebuild.
- Without a paid membership there is no Developer ID or notarization, so Kumo runs only on Macs the user builds it on.

## Keychain

Tested on 2026-10-22 on macOS 27.2 with the spike in `spikes/keychain-session/` at the tag `archive/spikes`, a sandboxed app signed the same way, with an app group and no provisioning profile.

- Only the file-based login keychain works. `SecItemAdd`, `SecItemCopyMatching`, `SecItemUpdate` and `SecItemDelete` all succeed from the sandbox.
- The data protection keychain (`kSecUseDataProtectionKeychain`) fails with `errSecMissingEntitlement` (-34018), with or without the app group as `kSecAttrAccessGroup`. secd ignores the app-group entitlement "because of invalid application signature or incorrect provisioning profile".
- A `keychain-access-groups` or `com.apple.application-identifier` entitlement needs a profile. Without one, AMFI kills the app at launch ("No matching profile found", -413).
- The login keychain drops `kSecAttrAccessible` and `kSecAttrSynchronizable` without an error.
- An item's ACL names a code requirement: the bundle ID plus the leaf certificate's common name, `Apple Development: apple@ranokay.com (5372GRC3D8)`. A rebuild with a new cdhash reads the item without a prompt. Whether a renewed certificate still matches is untested.
- Another app on the same team can't read the secret (`errSecAuthFailed`, -25293), but it can see the item, overwrite it and delete it, and its item with the same service and account blocks the first app's add (`errSecDuplicateItem`, -25299). Kumo and Kumo Dev therefore use different service names.
- `kSecUseAuthenticationUIFail` and `LAContext.interactionNotAllowed` don't stop the login keychain's access dialog. Only the deprecated `SecKeychainSetUserInteractionAllowed(false)` does.
