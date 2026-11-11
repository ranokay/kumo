# How MEGA splits a new Version's change batch

MEASURE-1 from `docs/testing.md`: how often the two halves of a new Version
arrive more than 1 second apart. Measured on 2026-11-01 against `kumo-test-mega`
with the SDK adapter at the repository's pinned MEGA SDK (v10.21.0,
`d1c0cb7`) on macOS 27.2.

## Result

| Versioning | Uploads | Arrived in one callback | Split across callbacks | More than 1 second apart | Worst gap |
|---|---|---|---|---|---|
| On | 20 | 20 | 0 | 0 | 0.000 s |
| Off | 20 | 20 | 0 | 0 | 0.000 s |

No pair split in 40 uploads, so MEASURE-1 measured no gap at all. The timing of
a split pair therefore remains unmeasured: these uploads show only that MEGA
did not split them. In every case the watcher's `onNodesUpdate` carried both
nodes together:

- Versioning on: the new node and the old node re-parented under it, the shape
  `docs/research/mega-node-handles.md` records from the SDK's parser test.
- Versioning off: the old node removed and the new node added.

The raw output is `spikes/version-batches/results-2026-11-01.txt` at the tag `archive/spikes`.

## What it means for Kumo

- These 40 uploads do not establish that a future split pair reaches the
  working-set signal before its 1-second delay. ADR-0004's signal covers
  whatever gap a split has only while it stays under that delay; the harness
  would record a split's gap if one occurred.
- `ItemStoreVersionHalves.lifetime` is 2 seconds: twice the signal so a pair
  that straddles the callback boundary is still paired, and short enough that
  an unrelated file of the same name added later does not inherit the
  identifier. A future measurement that sees a longer split should raise it.
- The server can still split the two action packets; the SDK suite can't force
  that. The fake MEGA delivers both split orders for the logic tests, and the
  change application keeps each half for the window above.

## Method

The spike in `spikes/version-batches/`, at the tag `archive/spikes`, is a
standalone xcodegen test bundle; it is outside the app's targets and every gate. `./run.sh` builds the cached SDK,
generates its project and runs its one test.

- Two `MegaSDKAdapter`s sign in as `kumo-test-mega` in the same process: a
  writer and a watcher. The watcher registers `onNodesUpdate`; the writer
  uploads.
- For each file, the writer uploads version 1, waits for the watcher to see it,
  then overwrites the local file and uploads version 2 under the same name.
  Each file has a unique name in a fresh `/Kumo tests/<stamp>-version-batches`
  folder, so a pair is never confused with another file's.
- The watcher records the time of every callback and the handles each carries.
  A pair is one callback when both halves are in the same entry; otherwise the
  gap is the difference between the two entries.
- The harness reads the Account's versioning setting before the run, sets it
  on and off for the two halves of the measurement, restores it at the end even
  when the run fails, and deletes its run folder.

The test accounts' sessions are ordinary `MegaSDKAdapter` sessions; the harness
logs both out when it finishes.

## Rerun

From a checkout of the tag `archive/spikes`, which builds the harness against
the adapter as it stood at that tag:

```sh
spikes/version-batches/run.sh
```

The output lands in `spikes/version-batches/out/`; the filtered measurement is
the `results-*.txt` file. `KUMO_MEASURE_ACCOUNT` names another keychain item
than `kumo-test-mega`. The harness only writes inside its `/Kumo tests/` run
folder and deletes it when done.
