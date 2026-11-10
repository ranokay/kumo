# How APFS folds names on the Drive's volume

Measured on 2026-11-06 on this Mac, macOS 27.2 (26B123), on the APFS volume
`Macintosh HD - Data` mounted at `/System/Volumes/Data`. That is the volume the
File Provider Drives under `~/Library/CloudStorage/` live on. The test ran in a
temporary folder outside that Drive tree.

## Method

For each pair, a fresh directory held the first name, created with
`open(O_CREAT|O_EXCL)`. The second name was created the same way. `EEXIST` and
the same `st_ino` mean the volume treats the two spellings as one name; two
entries mean it does not. Swift's `String ==` is not used: it compares
canonically, so it would call every normalization pair equal without asking the
volume.

## Results

| First name | Second name | The volume |
|---|---|---|
| `café.txt` (U+00E9) | `cafe\u{0301}.txt` (e + U+0301) | same |
| `ß.txt` | `ss.txt` | same |
| `ς.txt` (final sigma) | `σ.txt` | same |
| `\u{212A}.txt` (Kelvin sign) | `k.txt` | same |
| `ﬁ.txt` (fi ligature) | `fi.txt` | same |
| `ı.txt` (dotless i) | `i.txt` | different |
| `Case.txt` | `case.txt` | same |

The directory listing keeps the spelling each name was created with.

## What it means for Kumo

The volume folds names with Unicode's full case folding and compares them
canonically, so the measured pairs agree with
`name.folding(options: .caseInsensitive, locale: nil)`
`.precomposedStringWithCanonicalMapping`. `lowercased()` alone is not enough: it
keeps `ß`, `ς` and `ﬁ`, and the volume calls each of those equal to its folded
spelling. The dotless `ı` stays distinct from `i`.

`MacName.key` in `KumoLogic` implements that rule, and its test carries these
pairs. It is the rule Kumo uses for a name clash (ADR-0005), which is stricter
than MEGA's own byte-exact comparison.

## Limits

Only this volume and this macOS version were measured. A case-sensitive APFS
volume, a network volume, and other macOS versions are untested.
