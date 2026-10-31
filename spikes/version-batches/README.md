# New Version batch measurement

MEASURE-1 from `docs/testing.md`: how often the two halves of a new Version
arrive more than 1 second apart. The result is in
`docs/research/mega-version-batches.md` and the raw output is
`results-2026-11-01.txt`.

The harness links a second writer and a watching client to the same test
Account through Kumo's SDK adapter. For each upload it gives a file a new
Version and timestamps every `onNodesUpdate` callback. It runs 20 Versions with
versioning on and 20 with it off, prints each pair's batch count and gap, then
restores the Account's original setting and deletes its run folder.

```sh
./run.sh
```

`run.sh` builds the cached MEGA SDK, generates `VersionBatches.xcodeproj` with
xcodegen, runs its one test, and writes the filtered output under `out/`. It
uses the `kumo-test-mega` keychain item; `KUMO_MEASURE_ACCOUNT` names another.

This folder is a spike: it has its own `KumoMega` and test targets and is not in
`project.yml`, `mise.toml` or any gate. `VersionBatches.xcodeproj`, `build/` and
`out/` are gitignored.
