# Swift on MEGA's official SDK

Kumo is written in Swift 6: a File Provider extension plus a SwiftUI menu-bar app. It talks to MEGA through MEGA's official C++ SDK (`meganz/sdk`, BSD 2-Clause), through a small Objective-C++ layer of Kumo's own over the SDK's C++ API (ADR-0019). The File Provider framework is native to Swift and Objective-C (`docs/research/fp-api-feature-map.md`). The SDK already implements MEGA's encryption, change feed, transfers, ranged reads and thumbnail fetches, and MEGA maintains it (`docs/research/mega-sdk.md`).

## Considered options

- **A .NET host app with a thin Swift extension**, as Air Live Drive does. Rejected: it still needs a Swift extension, and adds a socket hop that stalls Finder whenever the host app is down.
- **Our own MEGA protocol client in Swift.** Rejected: reimplementing MEGA's cryptography and change feed is large and fragile, and it would fall behind MEGA's server changes.
- **rclone's MEGA backend.** Rejected: it is Go code behind a CLI, built on `go-mega`, a community reimplementation of MEGA's protocol, and has no Objective-C or Swift binding.
