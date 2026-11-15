# macOS packages in a File Provider

Measured on 2026-11-15 on this Mac (macOS 27.2, Xcode's macOS 27 SDK), for
ADR-0005's rule that a conflict inside a package resolves at the package.

## Which extensions conform to `com.apple.package`

`UTType(filenameExtension:)` is **not** the lookup to use. For `.rtfd`,
`.pages`, `.numbers`, `.xcodeproj` and `.photoslibrary` it answers with a
*dynamic* type (`dyn.ah62d4rv4ge81e7dgqu` and the like) that is not declared and
does not conform to `com.apple.package`. `UTType(tag:tagClass:conformingTo:)`
does resolve the system's declarations:

| extension | type | conforms to `com.apple.package` |
|---|---|---|
| `rtfd` | `com.apple.rtfd` | yes |
| `pages` | `com.apple.iwork.pages.pages` | yes |
| `numbers` | `com.apple.iwork.numbers.sffnumbers` | yes (measured `UTType(tag:)` → `com.apple.iwork.numbers.numbers`) |
| `rtf` | `public.rtf` | no |
| `txt` | `public.plain-text` | no |
| `app` | `com.apple.application-bundle` | yes |

`com.apple.rtfd` is declared by TextEdit's `CFBundleDocumentTypes` entry with
`LSTypeIsPackage` (`/System/Applications/TextEdit.app/Contents/Info.plist`),
which is why the type exists even where the extension does not.

`URL.resourceValues(forKeys: [.isPackageKey])` reports `true` for an `.rtfd`
folder both on a plain volume and through a File Provider Drive whose extension
returns `.folder` as the item's content type.

## What makes TextEdit open a hand-made `.rtfd`

A folder holding a `TXT.rtf` whose bytes are a real RTF document
(`{\rtf1\ansi\deff0{\fonttbl{\f0 Helvetica;}}\f0\fs24 …}`) opens in TextEdit
through the Drive's Finder folder, whether it is the Conflicted copy or the
cloud package. A `TXT.rtf` whose bytes are plain text does not: TextEdit's RTF
parser refuses it and reports "The document … could not be opened", before any
of Kumo's code runs. The CONF-9 live run on 2026-11-15 showed both, which is why
its fixtures wrap their text in RTF.
