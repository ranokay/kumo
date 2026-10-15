# File Provider signing spike

A minimal replicated File Provider (one file, `hello.txt`) built with `swiftc` and `codesign`, without an Xcode project. It answers which signatures macOS accepts. The results are in `docs/research/signing.md`.

```sh
./build.sh team      # or adhoc; writes out-<variant>/ (gitignored)
./test.sh team       # registers the extension, adds the domain, lists and reads hello.txt
```

The first run of `test.sh` leaves the domain disabled. Enable `FPSpike-<variant>` in System Settings > General > Login Items & Extensions > File Providers, then run `test.sh` again.

Clean up afterwards:

```sh
./test.sh team --remove   # removes the domain and unregisters the extension
rm -rf out-team
```
