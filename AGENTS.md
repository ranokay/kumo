# Kumo

Kumo is a macOS app that puts a MEGA account in Finder through Apple's File Provider framework. Cloud files appear as dataless placeholders, download when opened, and can be kept downloaded for offline use. It is built for one user on their own Mac.

Build tickets are the sub-issues of the [Kumo v1 build spec](https://github.com/ranokay/kumo/issues/50). The next ticket is the first open one, in order, with no open blocker and no assignee.

Tests follow `docs/testing.md`: its layers, seams, gates and the scenario IDs build tickets cite. Read it before writing or running a test.

Write or review code with `CODING_STANDARDS.md`; reviewers apply its rules to every PR.

Spawn every subagent at the highest effort the harness offers. Claude Code's subagent model is set in `.claude/settings.json`; a T3 child uses the model named in its launch.

## Assets

App icons, menu bar images, and branding live in `assets/brand/`. Read
[the asset guide](assets/brand/README.md) before wiring or changing them.

## Prior findings

Prior findings live in `docs/research/README.md`. Read the matching note before re-investigating MEGA, the MEGA SDK, File Provider, Finder, signing or diagnostics.

## Constraints

- Sign every build with the Personal Team identity `Apple Development: apple@ranokay.com` (team `2W2K6387KJ`). Ad-hoc signatures lose the app-group container. App-group IDs take the form `2W2K6387KJ.group.<bundle-id>`, and no provisioning profile is needed.
- A File Provider app's first domain arrives disabled, and no API enables it: ask the user to click Enable in the banner in the Drive's Finder window. `docs/research/drive-labels.md` and `docs/research/fp-switched-off.md` cover when later domains arrive enabled and what each switch does.
- Keep source, build output and test data outside `~/Library/CloudStorage/`. Folders there belong to File Provider domains, which evict files and sync whatever lands in them.
- Air Live Drive is a behavioural reference: compare against its observable behaviour and bundle metadata, and write Kumo's code from Apple's documentation and the MEGA SDK.
- Inspect File Provider state with `fileproviderctl evaluate <path>` and `/usr/bin/log show`. In zsh, plain `log` is a shell builtin.
- Use REA (the `reverse-engineer-anything` skill) for claims about shipped binaries such as Air Live Drive or MEGAsync.

## Agent skills

### Issue tracker

Issues live in the private GitHub repo `ranokay/kumo`, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default triage labels are used unchanged. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
