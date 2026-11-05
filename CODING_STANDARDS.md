# Coding standards

Reviewers apply these rules to every PR. `hk.pkl` checks the mechanical ones.

## Docs

- A claim about how MEGA, the MEGA SDK, macOS, File Provider or Finder behaves names its source: a note in `docs/research/`, a header or source file as `path:line`, or a prototype's evidence. A claim nobody has checked says it's untested. ADR-0004, ADR-0009 and ADR-0014 each stated a fact that later research disproved, and none cited a source for it.
- An ADR that changes what an earlier ADR decided names that ADR, and the earlier ADR gets a line pointing to the new one.

## Concurrency

- A wait for an external event names the paths that resume it, and has a test for each path where the callback never comes: cancelled before registration, cancelled during an actor hop, native object gone, and shutdown. Decide cancellation and register the waiter in one non-suspending step.
- Process termination waits for every engine's shutdown to finish. A bounded wait reports failure instead of letting the process exit mid-write.

## Proof

- A test that still passes with the behaviour under test removed proves nothing. Name the assertion that fails when the behaviour is gone.
- A failure blamed on the environment cites the same test on the base commit, with run ids or log lines. "Could not reproduce" leaves the finding open.
