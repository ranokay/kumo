# Keychain session spike

A sandboxed app bundle, built with `swiftc` and `codesign` like `spikes/fp-signing/`, that adds, reads, updates and deletes one generic password. It answers which keychain the menu-bar app can keep the MEGA session in when it is signed with the Personal Team identity `Apple Development: apple@ranokay.com` (team `2W2K6387KJ`), with an app group and no provisioning profile.

Tested on 2026-10-22 on macOS 27.2 (26B5091g), Swift 6.4.

```sh
./build.sh a [tag]       # dev.ranokay.kcspike, group 2W2K6387KJ.group.dev.ranokay.kcspike; writes out/a/ (gitignored)
./build.sh b [tag]       # dev.ranokay.kcspike.dev with its own group, standing in for "Kumo Dev"
./build.sh a-kag         # a, plus keychain-access-groups 2W2K6387KJ.dev.ranokay.kcspike
./build.sh a-appid       # a-kag, plus com.apple.application-identifier and com.apple.developer.team-identifier
./run.sh a file add      # run.sh <variant> <file|dp|dp-group|dp-kag> <add|read|attrs|update|delete> [flags]
```

The tag goes into a generated `BuildTag.swift`, so `./build.sh a 2` is a code change with a new cdhash, built and signed at the same path. Every query sets `kSecUseAuthenticationUIFail`, or an `LAContext` with `interactionNotAllowed` when given `--lacontext`. The process also calls `SecKeychainSetUserInteractionAllowed(false)` unless given `--allow-legacy-ui`, because neither query option stops the file keychain's dialog (see "Prompts" below). Flags are listed at the top of `src/main.swift`.

## Result

Only the file-based login keychain works under this signing. The data protection keychain refuses the app, and the entitlements that would grant it access stop the app from launching without a profile.

| Mode | App and call | OSStatus | Notes |
|---|---|---|---|
| file | A `SecItemAdd` | 0 | Stored in `login.keychain-db` |
| file | A `SecItemCopyMatching`, data and attributes | 0 | Returns the value |
| file | A `SecItemUpdate` | 0 | |
| file | A `SecItemDelete` | 0 | |
| dp, no access group | A `SecItemAdd` | -34018 `errSecMissingEntitlement` | secd: "Client has neither com.apple.application-identifier nor com.apple.security.application-groups nor keychain-access-groups entitlements" |
| dp, no access group | A `SecItemCopyMatching` | -25300 `errSecItemNotFound` | The only access group secd grants the app is `com.apple.token` |
| dp-group | A `SecItemAdd` | -34018 | secd: "Entitlement com.apple.security.application-groups=( "2W2K6387KJ.group.dev.ranokay.kcspike" ) is ignored because of invalid application signature or incorrect provisioning profile" |
| dp-group | A `SecItemCopyMatching` | -34018 | secd: "Client explicitly specifies access group 2W2K6387KJ.group.dev.ranokay.kcspike but is only entitled for ( "com.apple.token" )" |
| dp, dp-group | A launched with `open`, `SecItemAdd` | -34018 | Same as a direct exec |
| any | a-kag or a-appid, launch | killed, exit 137 | Never reaches `main`. amfid: "Restricted entitlements not validated, bailing out", AppleMobileFileIntegrityError -413 "No matching profile found". Kernel: "Code has restricted entitlements, but the validation of its code signature failed" |
| file | A build 2 reads build 1's item | 0 | New cdhash, same path, no prompt (interaction disabled, 9 ms) |
| file | A build 3 copied to a temporary directory, read | 0 | No prompt |
| file | B `SecItemCopyMatching`, attributes only, A's item | 0 | B sees the item exists |
| file | B `SecItemCopyMatching`, data, A's item | -25293 `errSecAuthFailed` | With interaction disabled. A, reading B's item, gets the same |
| file | B `SecItemAdd`, A's service and account | -25299 `errSecDuplicateItem` | A gets the same when B created the item first |
| file | B `SecItemUpdate`, A's item | 0 | B overwrote A's secret. A then read B's value |
| file | B `SecItemDelete`, A's item | 0 | B deleted A's item. A works the same way against B's item |
| dp-group | B `SecItemCopyMatching` with A's group | -34018 | B has no data protection access either |
| dp | B `SecItemCopyMatching` | -25300 | |
| file | A `SecItemAdd` with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and `kSecAttrSynchronizable: false` | 0 | Both attributes are dropped. The item has no `pdmn` or `sync` attribute, and reads return neither. Each alone also returns 0 |
| dp, dp-group | A `SecItemAdd` with both attributes | -34018 | |

## Rebuilds

securityd logs the ACL it evaluates. For an item A creates, decryption is allowed to one code requirement, or after a keychain prompt:

```
identifier "dev.ranokay.kcspike" and anchor apple generic and certificate leaf[subject.CN] = "Apple Development: apple@ranokay.com (5372GRC3D8)" and certificate 1[field.1.2.840.113635.100.6.2.1] /* exists */
```

The entry also records the creating build's hash and path, but a rebuild with a different cdhash, or a copy at another path, matches the requirement and reads silently. The item's partition list is `teamid:2W2K6387KJ`. A second ACL entry grants authorization tag 35 to any application. This spike did not decode the tag numbers. The behaviour it measured is in the table: another app on the same team updated and deleted the item without a prompt.

Not tested: whether a renewed `Apple Development` certificate still satisfies the requirement, which pins the leaf certificate's common name. The current certificate expires on 2027-04-06.

## Second app

B (`dev.ranokay.kcspike.dev`, same team, own app group) cannot read A's secret without a prompt. It can still see that the item exists, overwrite its data and delete it, and A's `SecItemAdd` fails with -25299 while B holds an item with the same service and account. Kumo and Kumo Dev therefore need different service names. Apps on other teams were not tested.

## Prompts

`kSecUseAuthenticationUIFail` and `LAContext.interactionNotAllowed` do not stop the file keychain's ACL dialog. Only `SecKeychainSetUserInteractionAllowed(false)` turns it off, and the call then returns -25293.

- With `kSecUseAuthenticationUIFail` alone, B's read of A's item hung until `timeout` killed it after 20 s (exit 124). securityd logged `QueryKeychainUse::queryUser` for KCSpike. After the kill, SecurityAgent owned no on-screen window.
- With `LAContext` alone, the dialog appeared, someone at the Mac clicked Always Allow, and the read returned 0 after 3286 ms. B's later reads returned 0 silently, with interaction disabled, because Always Allow adds B to that item's ACL. After A deleted and recreated the item, B got -25293 again.

## Clean up

Every `kumo-spike-keychain*` item was deleted, and `security find-generic-password -s <name>` finds none for each service the spike used. No data protection item was ever created. Each run leaves these containers, removed after this run with:

```sh
rm -rf out ~/Library/Containers/dev.ranokay.kcspike ~/Library/Containers/dev.ranokay.kcspike.dev \
  ~/Library/Group\ Containers/2W2K6387KJ.group.dev.ranokay.kcspike ~/Library/Group\ Containers/2W2K6387KJ.group.dev.ranokay.kcspike.dev
```
