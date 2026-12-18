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
  checksum-verified release into `~/Library/Caches/tartelet-ci` (CI: `$RUNNER_TEMP`). Xcode (27.2, build 27B52) and Swift
  (6.4.2) are pinned too, and the workflows run on the `xcode-27` image (`runs_on` in `steps.yml`), which carries that
  Xcode next to its default 27.1; the runner exports `DEVELOPER_DIR` to `/Applications/Xcode_27.2.app/...` when it exists,
  and a Mac without that path (this one) uses its selected Xcode and must report the same build. xcodegen is only reported.
- A signoff refuses, before it labels, cancels or posts anything, when a pinned tool differs (exit 3, both versions named:
  `xcode: found Xcode 26.3 …, the workflows pin Xcode 27.2 …`). `scripts/ci/run --toolchain` is that check alone.
  `scripts/ci/test/pr_test.rb` runs the real `scripts/ci/pr` against a scratch origin and a stub `gh`; it fails without the guard.
- Moving the pin: change `pinned` and `developer_dir` of `xcode`, `pinned` of `swift`, and `runs_on` in `steps.yml` together,
  pick an Xcode both the signing Mac and the image have (the image lists them in actions/runner-images
  `images/macos/xcode-27-arm64-Readme.md`), and keep the `runs-on:` of each workflow job equal to `runs_on` (`parity` checks).
- Honour-based: GitHub Free enforces no required check.
- A hosted macOS job can wait for a runner for 15+ minutes and then be cancelled at exactly 15m02s with zero steps
  (PR #1's `PackageTests` on `macos-15`, run 50169059659). That is queue starvation, not a test failure: `gh api
  repos/{owner}/{repo}/actions/jobs/<id>` shows an empty `runner_name`. Rerun it, or sign off locally.

## Changing the checks

- Add or change a check in `steps.yml`, then call it from a workflow job as a single-line `run: scripts/ci/run --only <step>`.
- The `parity` step fails, naming the step, when a `pull_request` workflow `run:` step is neither such a call nor in
  `not_mirrored` (with a reason), when a declaration names a step that is gone, when a list step runs in no workflow,
  and when a PR job's `if:` is not `pr_gate` (the `ci:local` switch), and when a job's `runs-on:` is not `runs_on`. Self-tests (the `ci-tests` step): every `scripts/ci/test/*_test.rb`.
- Keep `scripts/ci/*.rb` working on macOS's `/usr/bin/ruby` 2.6 as well as current Ruby (no endless methods or
  pattern matching; brace hash arguments before keyword arguments).
- A push that changes `.github/workflows/` is refused for gh's OAuth token when it lacks the `workflow` scope;
  push over SSH (`git push git@github.com:cloud-kinetix-labs/tartelet.git HEAD:refs/heads/<branch>`).
