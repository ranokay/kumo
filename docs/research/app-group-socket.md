# The extension reaches the app over an app-group socket

Tested on 2026-10-28 on macOS 27.2 with Xcode 27.0, with Kumo Dev at commit
`2c4dc25`, signed with the Personal Team identity `Apple Development:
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
at 2026-10-28 15:25:11, with the app at pid 13755 and the extension at pid
13759. Each line about connecting, sending or receiving was written after that
step succeeded.

```text
15:25:11.051 I  Kumo[13755:67576cf] app pid=13755 home=/Users/ranokay/Library/Containers/dev.ranokay.kumo.dev/Data bundle=dev.ranokay.kumo.dev
15:25:11.052 I  Kumo[13755:67576cf] app group=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev socket=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/kumo.sock pid=13755
15:25:11.052 I  Kumo[13755:67576cf] app listening socket=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/kumo.sock pid=13755
15:25:11.180 I  Kumo[13759:6757722] extension pid=13759 home=/Users/ranokay/Library/Containers/dev.ranokay.kumo.dev.fileprovider/Data bundle=dev.ranokay.kumo.dev.fileprovider domain=kumo-debug
15:25:11.180 I  Kumo[13759:6757722] extension group=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev socket=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/kumo.sock pid=13759
15:25:11.185 I  Kumo[13759:6757720] extension enumerated changes pid=13759
15:25:11.185 I  Kumo[13759:6757720] extension wrote /Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/ContainerCheck/request.txt pid=13759
15:25:11.186 I  Kumo[13759:6757720] extension connected socket=/Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/kumo.sock id=473B7B1E-4CE3-4492-8474-474049A13C29 pid=13759
15:25:11.186 I  Kumo[13759:6757720] extension sent request id=473B7B1E-4CE3-4492-8474-474049A13C29 pid=13759
15:25:11.186 I  Kumo[13755:67576e7] app received request id=473B7B1E-4CE3-4492-8474-474049A13C29 pid=13755
15:25:11.186 I  Kumo[13755:67576e7] app read /Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/ContainerCheck/request.txt text=pid 13759 sent request 473B7B1E-4CE3-4492-8474-474049A13C29 pid=13755
15:25:11.186 I  Kumo[13755:67576e7] app wrote /Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/ContainerCheck/answer.txt pid=13755
15:25:11.187 I  Kumo[13755:67576e7] app sent progress id=473B7B1E-4CE3-4492-8474-474049A13C29 pid=13755
15:25:11.187 I  Kumo[13755:67576e7] app sent answer id=473B7B1E-4CE3-4492-8474-474049A13C29 text=Kumo Dev answered from pid 13755 pid=13755
15:25:11.187 I  Kumo[13759:6757720] extension received progress id=473B7B1E-4CE3-4492-8474-474049A13C29 pid=13759
15:25:11.187 I  Kumo[13759:6757720] extension received answer id=473B7B1E-4CE3-4492-8474-474049A13C29 text=Kumo Dev answered from pid 13755 pid=13759
15:25:11.187 I  Kumo[13759:6757720] extension read /Users/ranokay/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev/ContainerCheck/answer.txt text=pid 13755 answered pid=13759
```

The container check is separate from the socket answer. The extension wrote
`ContainerCheck/request.txt`, the app read it and wrote `ContainerCheck/answer.txt`,
and the extension read that. The directory held exactly those two files:

```text
59 bytes  request.txt
18 bytes  answer.txt
```

The item's name is the answer the extension decoded off the socket, not a file
name. `fileproviderctl evaluate` on it:

```text
displayName = "Kumo Dev answered from pid 13755";
filename = "Kumo Dev answered from pid 13755.txt";
itemIdentifier = answer;
documentSize = 32;
typeIdentifier = "public.plain-text";
```

The second Drive arrived enabled. `--probe-domain` at 15:25:29, app pid 17702:

```text
15:25:29.347 I  Kumo[17702:67589ec] probe requested pid=17702
15:25:29.381 I  Kumo[17702:67589ec] probe domain added id=kumo-debug-probe pid=17702
15:25:29.387 I  Kumo[17702:67589ec] probe domain present id=kumo-debug-probe userEnabled=true pid=17702
15:25:29.452 I  Kumo[17702:67589ec] probe domain removed pid=17702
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
- The socket path is 87 bytes, below Darwin's 104-byte `sun_path` limit. A longer
  home directory would need a shorter socket file name.
- The app must be running. The extension does not launch it yet (ADR-0002's
  `NSWorkspace` start is later work); with the app down the item is named
  "Kumo app unreachable.txt", and the extension retries on the next lookup
  because only an answer is cached.
- Each process runs in its own sandbox home: the app at
  `~/Library/Containers/dev.ranokay.kumo.dev/Data` and the extension at
  `~/Library/Containers/dev.ranokay.kumo.dev.fileprovider/Data`. Both reach the
  same group container at
  `~/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev`, where the
  socket and both receipts live.
