# Local CI mode: PR checks on a Mac, signed off on the PR

Every PR check is a step in `scripts/ci/steps.yml` (name, command, time limit, tools). GitHub's workflows run each
one with `scripts/ci/run --only <step>`; `scripts/ci/pr` runs the whole list on this Mac. Same commands in both.

## Use it

- Iterate: `scripts/ci/pr --only package-tests` (or any `--only a,b`; `--list` prints the steps). It never posts.
- Sign off: `scripts/ci/pr [PR]` with no `--only` (default: the current branch's PR). It cancels the head's in-flight
  remote `pull_request` runs, labels the PR `ci:local` (remote PR jobs then skip instead of queueing), runs every
  step, and posts `signoff/<step>` commit statuses on the head plus one PR comment that a rerun edits.
- Back to GitHub: `gh pr edit <n> --remove-label ci:local`; the unlabel event runs the jobs again. `main` pushes
  always run remotely.
- On smian-mac16 wrap a full run in `chief-heavy` (it runs every package's tests and a Release build).

## How it behaves

- It tests the PR head merged onto the fetched base, in a detached worktree under `<repo>/.worktrees/ci-local-pr-*`
  that is removed on exit, never your working tree. A non-clean merge stops it. The PR's own `steps.yml` is used; a PR
  without one can only run `--only`/`--no-signoff` with this checkout's list.
- A fresh push can take seconds to reach `refs/pull/N/head`; it retries the fetch for ~30s before refusing a stale head.
- Every step runs even after one fails; a step past its `timeout_minutes` is stopped with everything it started.
- Toolchain: `pinned` tools are asserted by name before any step runs. SwiftLint is installed from the pinned,
  checksum-verified release into `~/Library/Caches/tartelet-ci` (CI: `$RUNNER_TEMP`). Xcode, Swift and xcodegen are
  not pinned by the workflows (macos-15 image default), so their versions are only reported, in the comment too.
- Honour-based: GitHub Free enforces no required check.

## Changing the checks

- Add or change a check in `steps.yml`, then call it from a workflow job as a single-line `run: scripts/ci/run --only <step>`.
- The `parity` step fails, naming the step, when a `pull_request` workflow `run:` step is neither such a call nor in
  `not_mirrored` (with a reason), when a declaration names a step that is gone, when a list step runs in no workflow,
  and when a PR job's `if:` is not `pr_gate` (the `ci:local` switch). Self-tests: `ruby scripts/ci/test/ci_test.rb`.
- Keep `scripts/ci/*.rb` working on macOS's `/usr/bin/ruby` 2.6 as well as current Ruby (no endless methods or
  pattern matching; brace hash arguments before keyword arguments).
- A push that changes `.github/workflows/` is refused for gh's OAuth token when it lacks the `workflow` scope;
  push over SSH (`git push git@github.com:cloud-kinetix-labs/tartelet.git HEAD:refs/heads/<branch>`).
