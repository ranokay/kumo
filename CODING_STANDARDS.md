# Coding standards

Reviewers apply these rules to every PR. `hk.pkl` checks the mechanical ones.

## Docs

- A claim about how MEGA, the MEGA SDK, macOS, File Provider or Finder behaves names its source: a note in `docs/research/`, a header or source file as `path:line`, or a prototype's evidence. A claim nobody has checked says it's untested. ADR-0004, ADR-0009 and ADR-0014 each stated a fact that later research disproved, and none cited a source for it.
- An ADR that changes what an earlier ADR decided names that ADR, and the earlier ADR gets a line pointing to the new one.
