# Workflow

How a change reaches `main` in Kumo. The global Git workflow applies; this file records Kumo's own choices.

## Where to work

- Sessions run one at a time in the main checkout, `~/Downloads/workspaces/kumo`. Start from a current `main` (`git switch main && git pull --ff-only`), then branch for the ticket. The main checkout holds the gitignored MEGA SDK source and build under `spikes/mega-sdk-cli/vendor/`.
- Use a worktree only to run a second session at the same time, such as a research ticket beside a grilling session. Create it through T3 (`delegate_task` with `isolation: "worktree"`, or `t3_thread_launch` with a worktree strategy) so the thread is bound to it. A worktree has no `vendor/`; read the SDK from the main checkout.
- Remove the worktrees and local branches you created once their branch is pushed or merged.

## Branches and pull requests

- Every change reaches `main` through a PR. Push nothing to `main` directly.
- Name branches by kind: `docs/<slug>` for ADRs, research notes and glossary changes, `chore/<slug>` for tooling, and `prototype/<slug>` or `research/<slug>` for throwaway work that is pushed and never merged.
- Squash-merge. The PR title becomes the commit subject, in Conventional Commit style: `docs: add ADR-0017, thumbnails show MEGA's preview and wait until Kumo can fetch it`.
- While the PR is open, a resolution comment links the PR. Links to `blob/main/...` return 404 until it merges.

## Checks

- `mise install`, then `hk install` once per clone. The pre-commit hook runs the platform-independent checks in `hk.pkl` on staged files.
- `mise run check` runs them over the whole tree, as the Check workflow does on every PR and push to `main`.

## Review and merge

- CodeRabbit and Greptile review PRs. Reviewers apply `CODING_STANDARDS.md`.
- Merge when, on the PR's latest commit, the Check workflow and SonarCloud's quality gate pass and every CodeRabbit and Greptile comment is fixed or answered on the PR.
- Copilot and Codex reviews are optional. A quota or usage-limit message from either doesn't block the merge, so don't wait for them.
