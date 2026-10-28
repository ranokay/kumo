# The extension reaches the app over an app-group socket

Tested on 2026-10-28 on macOS 27.2 with Xcode 27.0, with Kumo Dev at commit
`c7813a2`, signed with the Personal Team identity `Apple Development:
apple@ranokay.com` (team `2W2K6387KJ`), the app sandbox on both bundles and no
provisioning profile.

## Result

| Question | Result |
|---|---|
| Does the sandboxed extension connect to the sandboxed app over a Unix-domain socket in the app group? | Yes |
| Can both processes read and write the app-group container? | Yes |
| Does a second Kumo Dev Drive arrive enabled? | Yes |

ADR-0002's open question is answered yes. The extension forwards to the app over
an `AF_UNIX` socket at `<group container>/kumo.sock`, and both processes use the
container at `~/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev`.

## Method

- Kumo Dev's bundle ID is `dev.ranokay.kumo.dev`; its app group is
  `2W2K6387KJ.group.dev.ranokay.kumo.dev`. Kumo's own bundle ID is
  `dev.ranokay.kumo`, with its own group.
- The debug Drive `kumo-debug` ("Kumo Dev Debug") holds one file item, `answer`.
  The app adds it at launch. The user enabled it once with Finder's Enable
  button; that was the only human step.
- The app listens on the socket. `--signal-drive` signals the Drive's root and
  working set so fileproviderd asks the extension again; `--probe-domain` adds a
  second Drive, records its `userEnabled` state and removes it.
- The extension's enumerator writes `ContainerCheck/request.txt`, sends
  `.appDescription(id:)`, receives `.progress(.started)` and
  `.answer(.appDescription)`, reads `ContainerCheck/answer.txt`, and names the
  item from the answer text.
- The app reads `ContainerCheck/request.txt`, writes
  `ContainerCheck/answer.txt`, and replies progress then the answer. Both
  receipt files have fixed names, so later runs overwrite them instead of adding
  files.

## Evidence

The log lines below come from
`/usr/bin/log show --last 2m --info --predicate 'subsystem == "dev.ranokay.kumo.dev"'`
at 2026-10-28 15:19:55, with the app at pid 88164 and the extension at pid
88168. Each line about connecting, sending or receiving was written after that
step succeeded.

```
15:19:55.795 I  Kumo[88164:6749f16] app pid=88164 home=/Users/ranokay/Library/Containers/dev.ranokay.kumo.dev/Data bundle=dev.ranokay.kumo.dev
15:19:55.796 I  Kumo[88164:6749f16] app group=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev socket=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/kumo.sock pid=88164
15:19:55.796 I  Kumo[88164:6749f16] app listening socket=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/kumo.sock pid=88164
15:19:55.961 I  Kumo[88168:6749f54] extension pid=88168 home=/Users/ranokay/Library/Containers/dev.ranokay.kumo.dev.fileprovider/Data bundle=dev.ranokay.kumo.dev.fileprovider domain=kumo-debug
15:19:55.961 I  Kumo[88168:6749f54] extension group=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev socket=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/kumo.sock pid=88168
15:19:55.965 I  Kumo[88168:6749f53] extension enumerated changes pid=88168
15:19:55.965 I  Kumo[88168:6749f53] extension wrote /Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/ContainerCheck/request.txt pid=88168
15:19:55.965 I  Kumo[88168:6749f53] extension connected socket=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/kumo.sock id=702DBD62-05D3-4F2F-BE7C-B0294805E09E pid=88168
15:19:55.965 I  Kumo[88168:6749f53] extension sent request id=702DBD62-05D3-4F2F-BE7C-B0294805E09E pid=88168
15:19:55.966 I  Kumo[88164:6749f30] app received request id=702DBD62-05D3-4F2F-BE7C-B0294805E09E pid=88164
15:19:55.966 I  Kumo[88164:6749f30] app read /Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/ContainerCheck/request.txt text=pid 88168 sent request 702DBD62-05D3-4F2F-BE7C-B0294805E09E pid=88164
15:19:55.966 I  Kumo[88164:6749f30] app wrote /Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/ContainerCheck/answer.txt pid=88164
15:19:55.966 I  Kumo[88164:6749f30] app sent progress id=702DBD62-05D3-4F2F-BE7C-B0294805E09E pid=88164
15:19:55.966 I  Kumo[88164:6749f30] app sent answer id=702DBD62-05D3-4F2F-BE7C-B0294805E09E text=Kumo Dev answered from pid 88164 pid=88164
15:19:55.966 I  Kumo[88168:6749f53] extension received progress id=702DBD62-05D3-4F2F-BE7C-B0294805E09E pid=88168
15:19:55.966 I  Kumo[88168:6749f53] extension received answer id=702DBD62-05D3-4F2F-BE7C-B0294805E09E text=Kumo Dev answered from pid 88164 pid=88168
15:19:55.966 I  Kumo[88168:6749f53] extension read /Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/ContainerCheck/answer.txt text=pid 88164 answered pid=88168
```

The container check is separate from the socket answer. The extension wrote
`ContainerCheck/request.txt`, the app read it and wrote `ContainerCheck/answer.txt`,
and the extension read that. The directory held exactly those two files:

```
-rw-r--r--  answer.txt    18 bytes
-rw-r--r--  request.txt   59 bytes
```

The item's name is the answer the extension decoded off the socket, not a file
name. `fileproviderctl evaluate` on it:

```
displayName = "Kumo Dev answered from pid 88164";
filename = "Kumo Dev answered from pid 88164.txt";
itemIdentifier = answer;
documentSize = 32;
typeIdentifier = "public.plain-text";
```

The second Drive arrived enabled. `--probe-domain` at 15:20:26, app pid 91015:

```
15:20:26.860 I  Kumo[91015:674b45f] probe requested pid=91015
15:20:26.886 I  Kumo[91015:674b45f] probe domain added id=kumo-debug-probe pid=91015
15:20:26.892 I  Kumo[91015:674b45f] probe domain present id=kumo-debug-probe userEnabled=true pid=91015
15:20:26.978 I  Kumo[91015:674b45f] probe domain removed pid=91015
```

Afterwards `fileproviderctl dump` lists only
`dev.ranokay.kumo.dev.fileprovider/kumo-debug` for Kumo Dev, and no probe folder
in `~/Library/CloudStorage/`.

## Notes for later tickets

- A Drive the system has already materialized is refreshed through the working
  set enumerator's `enumerateChanges`; the app's `signalEnumerator(for:)` call is
  what makes fileproviderd ask. The first listing, which created the item, ran
  through the folder's `enumerateItems`.
- The answer carries the app's PID, so the debug item is renamed on each app
  launch. That is test tooling, not the final naming rule.
- The socket path is 90 bytes, below Darwin's 104-byte `sun_path` limit. A longer
  home directory would need a shorter socket file name.
- The app must be running. The extension does not launch it yet (ADR-0002's
  `NSWorkspace` start is later work); with the app down the item is named
  "Kumo app unreachable.txt", and the extension retries on the next lookup
  because only an answer is cached.
- The write side of the socket and both container receipts work from the
  extension's own sandbox home at
  `~/Library/Containers/dev.ranokay.kumo.dev.fileprovider/Data`, not from the
  app's home.
