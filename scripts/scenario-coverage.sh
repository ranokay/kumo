#!/usr/bin/env bash
# Lists the scenario IDs in docs/testing.md that no test cites, with the open
# tickets that name each one. An ID with no test and no open ticket is a gap:
# its ticket closed without the test, or no ticket ever took it.
#
# --strict exits 1 when a gap exists. Without gh, the ticket column is skipped
# and --strict has nothing to check against.
set -euo pipefail

strict=false
[[ "${1:-}" == "--strict" ]] && strict=true

cd "$(git rev-parse --show-toplevel)"

# The measurements and the manual checklist below the scenarios are not tests.
ids=$(sed '/^## Measured once/q' docs/testing.md | grep -oE '^\| [A-Z]+-[0-9]+[a-z]? \|' | tr -d '| ')
total=$(wc -l <<<"$ids" | tr -d ' ')

tickets=""
have_gh=false
if command -v gh >/dev/null && tickets=$(gh issue list --state open --limit 500 \
  --json number,title,body --jq '.[] | "#\(.number)\t\(.title) \(.body)" | gsub("\n"; " ")' 2>/dev/null); then
  have_gh=true
fi

uncited=0
gaps=0
while read -r id; do
  if git grep -qwF -- "$id" -- Logic/Tests ExtensionTests LiveTests SDKTests; then
    continue
  fi
  uncited=$((uncited + 1))
  if ! $have_gh; then
    printf '%s\n' "$id"
    continue
  fi
  owners=$(grep -wF -- "$id" <<<"$tickets" | cut -f1 | tr '\n' ' ' || true)
  if [[ -z "$owners" ]]; then
    gaps=$((gaps + 1))
    owners="no open ticket"
  fi
  printf '%-12s %s\n' "$id" "$owners"
done <<<"$ids"

echo "$uncited of $total scenarios have no test."
if $have_gh; then
  echo "$gaps of them have no open ticket."
  if $strict && ((gaps > 0)); then
    exit 1
  fi
else
  echo "gh is unavailable, so open tickets were not checked."
fi
