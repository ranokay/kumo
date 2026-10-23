# How Finder labels a Drive

Tested on 2026-10-23 on macOS 27.2 (26B5091g), File Provider 4838.40.92.501.2, with the throwaway prototype in `prototypes/drive-labels/` on the branch `prototype/drive-labels`. The prototype is a Personal Team signed, read-only Drive with no MEGA, built under different app names. Each result comes from one run on one Mac. The branch's README has the details and screenshots. What Kumo sets is decided in [How does Finder label each Drive?](https://github.com/ranokay/kumo/issues/30).

## The label

- **One domain.** The sidebar, the path bar and the root's window title show the app's file name, "Kumo" for `Kumo.app`, and nothing else. The domain's display name never appears. Nor do `CFBundleName`, `CFBundleDisplayName`, the extension's display name or the executable name. System Settings lists the app by its file name too.
- **Several domains.** Every label becomes the file name, " - " and the domain's display name: "Kumo - first.account@example.com". When the others are removed, the last one goes back to "Kumo".
- A domain whose display name is empty is labelled "Kumo" even beside others.
- At the sidebar's default width Finder shows about 15 characters, so "Kumo - renamed@example.com" reads "Kumo - renamed…". The path bar and window title show the whole label.
- A new domain goes to the top of the provider's sidebar entries.
- A hidden domain (`isHidden`) gets no sidebar entry but counts as another domain, so it turns a lone Drive's label into "Kumo - <display name>". Its folder still appears in `~/Library/CloudStorage/`, and Finder lists it there.

## The folder

- The folder in `~/Library/CloudStorage/` is the file name without spaces, "-" and the display name without spaces: `Kumo-first.account@example.com`, and `KumoProto-…` for `Kumo Proto.app`. An empty display name gives `Kumo`. Finder's listing of `~/Library/CloudStorage/` shows each folder by its label instead.
- Adding a domain again with the same identifier and a new display name moves its folder to the new name within a second. Windows open inside the Drive follow the move. Their sidebar keeps the old label until a new window opens.
- Renaming the app's file changes the label but not existing folders, which keep the old prefix.

## Enabling

- The first domain stays disabled (`userEnabled = false`) until the user turns it on in System Settings > General > Login Items & Extensions > File Providers, or with the Enable button Finder shows in the Drive's windows. Each domain is on or off by itself (`docs/research/fp-switched-off.md`).
- Once a domain is on, a domain with a new identifier arrives with `userEnabled = true`.
- This survives removing every domain and unregistering the app and extension (`pluginkit -r`, `lsregister -u`): after reinstalling, a new domain arrived enabled.
- Untested: whether it survives a new signing certificate.
