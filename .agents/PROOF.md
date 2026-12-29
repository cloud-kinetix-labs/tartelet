# Tartelet PR proofing

Proof dispatcher: hosted; local fallback while the hosted routine is paused.

This file is the proofing playbook for `cloud-kinetix-labs/tartelet`. It follows Blacksmith Proof discipline ([blacksmith.sh](https://docs.blacksmith.sh/proof/overview)): read the pull request the way a reviewer would, write down every concrete claim, try each claim with real evidence, and report what was observed.

Tartelet is a macOS app. Managed cloud macOS VMs report `kern.hv_support = 0` and cannot run Tart guests. Only the bare-metal host (Apple Silicon, `kern.hv_support = 1`) can prove hypervisor, live-guest, signing, and live-UI claims.

Run every command from the repository root. Confirm a path, package, filter, or flag against the checked-out tree before using it.

## 1. When to run

Decide before any other work. The first rule that matches decides:

1. Label `no-proof`: never run. If `agent-proof` is also set, `no-proof` wins.
2. Label `agent-proof` (the request label): always run, on a draft or a docs-only PR too.
3. Draft PR: skip.
4. Docs or markdown only: skip a PR whose every changed file matches `proof-skip-paths`.
5. After a passing proof: skip a push that touches only tests or docs, meaning every file changed since the proved head matches `proof-exempt-paths`, unless that run had a claim or finding about tests or docs. The `td` field of the verdict line carries that qualification.
6. Otherwise: run.

A passing proof has `findings=0` and either `verdict=proven` or `verdict=partial` with `rest=deferred`.

Announce every skip in a PR comment that names the rule, for example `Proof skipped: draft PR`, `Proof skipped: every changed file matches proof-skip-paths`, or `Proof skipped: push touches only tests or docs after a passing proof at <sha> (proof-exempt-paths)`. A skip comment is not a report and carries no verdict line.

A docs-only PR is skipped even when it edits `docs/slots.md`. Apply the `docs/slots.md` row of the targeted matrix when the PR also changes code or carries `agent-proof`.

The two fenced blocks below are the machine-readable form of rules 4 and 5, and are read from this file on the default branch, so an edit to them applies once it has merged. Change a rule and its block together. Each block has exactly one info string, `proof-skip-paths` or `proof-exempt-paths`, and one glob per line, matched against the repository-root-relative path of each changed file: `**` matches any depth (`**/` also matches no directory), `*` stays within one path segment, a line starting with `#` is a comment, and blank lines are ignored.

Docs or markdown only (rule 4):

```proof-skip-paths
**/*.md
docs/**
```

Tests and docs (rule 5). `Packages/VirtualMachine/Sources/VirtualMachineTestSupport` (shared fakes) and `scripts/test-packages.sh` are not listed: a proof reruns after a change to either.

```proof-exempt-paths
**/*.md
docs/**
Packages/*/Tests/**
scripts/ci/test/**
```

## 2. Purpose and core proofing rules

### Claim-by-claim verification

1. Read the PR title, description, commits, review comments the author agreed to, and the full diff against the merge base.
2. Extract every concrete claim: behavior, command, exit code, file contract, UI state, performance, compatibility, and “does not change X”.
3. Name the **main claim** first: the single behavior the PR exists for.
4. For each claim, run the real code path and keep the command, stdout/stderr, exit status, and pass/fail counts.
5. A green CI job is supporting evidence. It does not replace a claim that CI never exercises.

### Verdict rubric

Use only these verdicts:

| Verdict | When to use |
|---|---|
| `PROVEN` | The claim was exercised on the real boundary that implements it, and the observed output matches the claim. |
| `PARTIALLY PROVEN` | Some of the claim was observed; a named remainder was not. |
| `DISPROVEN` | Observed behavior contradicts the claim. |
| `UNTESTABLE (needs bare metal)` | The claim needs a Tart guest, Apple Virtualization, live AppKit activation, Developer ID / notarization, or the real Keychain access group. |

On a cloud macOS VM (`kern.hv_support = 0`), never mark hypervisor, guest-VM, live menu-bar/Settings interaction, `NSRunningApplication` window activation, Developer ID signing, notarization, or Keychain access-group `566MC7D8D4.dk.shape.Tartelet` as `PROVEN`. Those claims are `UNTESTABLE (needs bare metal)` until Tier 2 runs.

### What counts as a finding

Count only the defects the PR causes or makes worse. A defect that behaves the same on the base (`main`) is pre-existing: list it under its own `Pre-existing` heading in the report, and leave it out of `findings=` and `Findings:`.

Show it is the same on the base, do not assume it. Check out the base SHA in a separate checkout under `$TMPDIR` (`git worktree add --detach`), run the same command there, and compare its output and exit status with the head's. Remove the checkout afterwards. Write the base SHA, the command and the result in the report. A defect the base run does not reproduce, or that the head makes worse, is a finding. So is one you could not run on the base. There is one exception:

A defect in code that no user can reach today (nothing outside tests uses it, or a switch has it off as shipped and no user can turn it on), shown on the head commit by a command and its output and never by reasoning alone, is listed under `Fix before switching this on` right below the verdict line, is not counted in `findings=` or `Findings: N`, and does not make the verdict `disproven`, not even where a secondary claim fails only because of it; the main claim still fails when what it promises does not work, every failed check is still named in the report, and in any doubt the defect counts.

### Anti-theater rule

A test that only restates the implementation, or a mock that never crosses the real boundary, is not proof.

When a PR touches a boundary that can be reached with a real subprocess, Unix socket, temp-dir file store, compiled fake `tart`, shell stub, loopback `sshd`, or loopback HTTP server, exercise that boundary. Existing package tests already do this in several places; run those tests, then add a targeted real-boundary check for any claim they do not cover.

Do not call the live GitHub API, the operator’s default Tart library, or the running production app unless the claim requires it and the host is isolated for that run.

### Read-only proofing

When acting as a PR proofer:

- Check out the PR head. Record exact base SHA and head SHA (`git rev-parse`).
- Do not commit, amend, rebase, or push to the PR branch.
- Temporary harnesses belong in `/tmp` or `$TMPDIR`, never in the PR tree.
- Report commands run, pass/fail counts, skipped tests with reasons, wall-clock time, and residual risks.
- Leave the working tree clean and stop every process the proof started.

### Host capability check

```sh
sysctl -n kern.hv_support
uname -m
xcodebuild -version
swift --version
```

| `kern.hv_support` | Default tier |
|---|---|
| `0` | Tier 1 only. Defer Tart guests, live SSH into a guest, live 2-seat handoffs, live UI, Developer ID, notarization, and the real Keychain access group. |
| `1` | Tier 1 first, then Tier 2 for claims that remain. |

Pinned CI toolchain (`scripts/ci/steps.yml`): Xcode 27.2 (`27B52`), Apple Swift 6.4.2, SwiftLint 0.65.1. `scripts/ci/run` downloads and verifies the pinned SwiftLint, XcodeGen and Fish releases when a selected step needs them.

## 3. Tier 1: Cloud macOS PR proofing (default — `kern.hv_support = 0`)

Use this tier on managed macOS VMs. It proves compile, lint, package tests, control-socket behavior, file stores, subprocess harnesses, and the ad-hoc signed Release app.

### Baseline CI parity checks

GitHub PR workflows call `scripts/ci/run --only <step>`. `scripts/ci/steps.yml` is the list those workflows must match. Confirm the mapping before trusting a local run:

| Workflow | Job | Command |
|---|---|---|
| `.github/workflows/swiftlint.yml` | `SwiftLint` | `scripts/ci/run --only parity,ci-tests,swiftlint` |
| `.github/workflows/tests.yml` | `PackageTests` | `scripts/ci/run --only package-tests` then `scripts/ci/run --only slots-check` |
| `.github/workflows/tests.yml` | `SignedAppBuild` | `scripts/ci/run --only signed-app-build` then `scripts/ci/run --only cli-harness` |

Parity itself:

```sh
scripts/ci/run --parity
scripts/ci/run --only parity,ci-tests,swiftlint
```

`parity` fails when a `pull_request` workflow step is neither a `scripts/ci/run` call nor declared in `not_mirrored`. `ci-tests` runs `scripts/ci/test/*_test.rb`. `swiftlint` runs `swiftlint --quiet --reporter github-actions-logging`.

Package tests (`scripts/test-packages.sh` runs `swift test --package-path` for every `Packages/*/Tests`):

```sh
scripts/ci/run --only package-tests
```

Packages with a `Tests` directory today: `Control`, `GitHub`, `History`, `Settings`, `VirtualMachine`. Packages without tests: `FileSystem`, `Keychain`, `Logging`, `MenuBar`, `Networking`, `Shell`, `SSH`. A PR that changes an untested package needs a targeted real-boundary check; `package-tests` will not cover it.

Slots check (`scripts/slots-check.sh`; fakes stand in for Tart, VMs, and the external pool; fails if a filter runs fewer tests than the script’s minimum):

```sh
scripts/ci/run --only slots-check
```

The script currently requires:

- `Packages/VirtualMachine` filter `SlotPlannerTests|FileSlotStoreTests` — at least 15 passed
- `Packages/Control` filter `SlotCommandScenarioTests|SlotCarryOutScenarioTests|SlotOverlapTests|ControlFlagKindTests` — at least 28 passed

Signed Release app (`scripts/build-app.sh "$CI_WORK/tartelet-build"`):

```sh
scripts/ci/run --only signed-app-build
```

That step runs `xcodegen generate`, builds ad-hoc signed Release `Tartelet.app` (`CODE_SIGN_IDENTITY=-`), checks the app and `Contents/Helpers/tartelet` are not coverage-instrumented, runs `codesign --verify --deep --strict` on the app and `codesign --verify --strict` on the helper, then runs `"$app/Contents/Helpers/tartelet" help` and checks the JSON envelope. The last line of a successful `scripts/build-app.sh` is the `.app` path. Direct equivalent:

```sh
scripts/build-app.sh "${TMPDIR:-/tmp}/tartelet-build"
```

`Tartelet.xcodeproj` is generated and gitignored.

### SwiftGen drift check

`swiftgen.yml` generates:

- `Packages/Settings/Sources/SettingsUI/Internal/Assets.swift`
- `Packages/MenuBar/Sources/MenuBar/Internal/L10n.swift`
- `Packages/Settings/Sources/SettingsDomain/Internal/L10n.swift`
- `Packages/Settings/Sources/SettingsUI/Internal/L10n.swift`

SwiftGen is not a CI step. If `swiftgen` is installed, run it from the repo root and fail the proof when generated files change:

```sh
if command -v swiftgen >/dev/null; then
  swiftgen
  git diff --exit-code -- \
    Packages/Settings/Sources/SettingsUI/Internal/Assets.swift \
    Packages/MenuBar/Sources/MenuBar/Internal/L10n.swift \
    Packages/Settings/Sources/SettingsDomain/Internal/L10n.swift \
    Packages/Settings/Sources/SettingsUI/Internal/L10n.swift
else
  echo "SKIP swiftgen: not installed"
fi
```

If SwiftGen is missing, record the skip. Do not treat a missing generator as a pass.

### Targeted verification matrix

Run the baseline checks on every PR that changes running code. Then add the rows whose paths the diff touches.

#### `Packages/Control`, `TarteletCLI`, `Tartelet/Sources` control wiring, `slots`

Real boundary: Unix socket (`ControlServer` + `ControlClient`), then the built helper.

What CI already runs:

```sh
swift test --package-path Packages/Control --filter ControlSocketTests
swift test --package-path Packages/Control --filter ControlServiceTests
scripts/ci/run --only slots-check
```

`ControlSocketTests` binds a real `ControlServer` on a temporary `/tmp/tt-*.sock` path and talks to it with `ControlClient`. The socket folder is `0700` and the socket is `0600`. `SlotRig` serves the same server on a temporary socket and drives `ControlClient` in-process. That proves protocol, refusals, and slots JSON. It does not prove the built `tartelet` process’s argv, stdout, stderr, or exit status.

For any PR that changes CLI parsing, help/schema/version, refusals, or exit codes, build the app and drive the embedded helper against the playground server from `docs/slots.md`. Keep the socket path short: `sun_path` holds 104 bytes including NUL (`ControlSocket.maximumPathBytes` is 103). `TARTELET_CONTROL_SOCKET` overrides the default socket (`~/Library/Application Support/dk.shape.Tartelet/control.sock`).

```sh
scripts/build-app.sh "${TMPDIR:-/tmp}/tartelet-build"
APP="${TMPDIR:-/tmp}/tartelet-build/Build/Products/Release/Tartelet.app"
TARTELET="$APP/Contents/Helpers/tartelet"

mkdir -p /tmp/slots
TARTELET_SLOTS_PLAYGROUND=/tmp/slots/control.sock \
  swift test --package-path Packages/Control --filter SlotPlaygroundTests &
PLAY_PID=$!

# Wait until the playground socket exists, then:
TARTELET_CONTROL_SOCKET=/tmp/slots/control.sock "$TARTELET" help
TARTELET_CONTROL_SOCKET=/tmp/slots/control.sock "$TARTELET" schema
TARTELET_CONTROL_SOCKET=/tmp/slots/control.sock "$TARTELET" slots
TARTELET_CONTROL_SOCKET=/tmp/slots/control.sock "$TARTELET" slots role add qa-1 --macos
# Capture stdout, stderr, and $? for every command the PR claims.

touch /tmp/slots/busy     # QA VM stop refuses
touch /tmp/slots/stop     # ends the playground
wait "$PLAY_PID" || true
```

Playground roles are `ci-mac`, `qa-1` (launcher VM), and `linux-1`. Record exit codes against `ControlExit`: `0` ok, `1` refused, `2` usage, `3` `--wait` still pending, `69` not running (`not-running`), `70` internal, `75` timed out (`timed-out`), `77` forbidden. With the playground stopped, `"$TARTELET" slots` must exit `69`.

Also run the helper with no socket override only when the claim is about default socket discovery, and never against a live operator app on a shared Mac.

#### `Packages/VirtualMachine` (pool, fleet, Tart wrapper, host probes, manual machines)

Real boundary: subprocesses. Domain fleet tests (`VirtualMachineFleetTests`, `VirtualMachinePoolsTests`) use fakes; they prove retry/backoff and pool rules, not `Tart.clone` / `run` / `ip` / `delete`.

Run the real-process suites when the diff touches Tart, locators, host probes, or manual machines:

```sh
swift test --package-path Packages/VirtualMachine --filter TartLocatorTests
swift test --package-path Packages/VirtualMachine --filter TartRunArgumentsTests
swift test --package-path Packages/VirtualMachine --filter HostSnapshotProviderTests
swift test --package-path Packages/VirtualMachine --filter HostProbeParsingTests
swift test --package-path Packages/VirtualMachine --filter ManualMachineProcessTests
swift test --package-path Packages/VirtualMachine --filter ManualMachineLibraryReadTests
swift test --package-path Packages/VirtualMachine --filter ProcessLauncherHostTests
swift test --package-path Packages/VirtualMachine --filter GitHubActionsRunnerStartScriptTests
swift test --package-path Packages/VirtualMachine --filter GitHubActionsRunnerSSHConnectionHandlerTests
```

What those suites actually do:

- `TartLocatorTests` writes executable shell shims and runs them through `ProcessShell`. A broken shim (`exec /nonexistent/tart.app/Contents/MacOS/tart`) must not hide a working candidate. Locator search paths in production are `/opt/homebrew/bin/tart` and `/Applications/tart.app/Contents/MacOS/tart`.
- `HostSnapshotProviderTests` scripts `ps` / `lsof` / `diskutil` and uses a shell stub `tart` that `sleep`s, then asserts a timed-out process is killed.
- `ManualMachineProcessTests` compiles `fake-tart.c` with `/usr/bin/cc` into a temporary `bin/tart`, then drives `ProcessShell`, detached `tart run`, real `ps`/`lsof` matching, and `FileManualMachineStore`. Failure modes include `tart run` exiting immediately (`exit-now` → status 3) and a refused guest shutdown.
- `GuestFixture` (`Packages/VirtualMachine/Tests/VirtualMachineDomainTests/Fakes/GuestFixture.swift`) runs guest start scripts in a local login shell with stubbed `uname`, `curl`, `sleep`, `sudo`, `open`, `loginctl`, and `systemd-run`.
- `ProcessLauncherHostTests` runs real `/bin` commands for exit status, both streams, timeouts, and output caps.
- `RetryingVirtualMachineIPAddressReader` retries `tart ip` every 2 seconds until cancelled. A PR that changes IP wait behavior needs a fake `tart` whose `ip` fails or hangs, not only a domain fake.

When a PR changes `Packages/VirtualMachine/Sources/VirtualMachineData/Tart.swift`, prove `clone`, `run`, `ip`, `list`, and `delete` against a compiled or shell fake `tart` on `PATH`/`TART_HOME` that records argv and can fail clone, hang `ip`, fail delete, or present a broken shim. Domain fakes are not enough for that claim.

Opt-in read-only host probe (skipped unless both variables are set). Run only when `tart` and a template exist, and only as a read:

```sh
TARTELET_LIVE_PROBE_HOME="$HOME/.tart" \
TARTELET_LIVE_PROBE_TEMPLATE="<stopped-template-name>" \
  swift test --package-path Packages/VirtualMachine \
  --filter testLiveHostSnapshotIsReadOnlyAndExplainsDecision
```

On a cloud VM with no Tart, record `SKIP: tart/template unavailable`. Do not clone, run, or delete guests in Tier 1.

#### `Packages/SSH`

`Packages/SSH` has no `Tests` directory, so `scripts/test-packages.sh` skips it. Production client: `CitadelSSHClient.connect(host:username:password:)`. `CitadelSSHConnection` streams stdout/stderr, enforces `maximumOutputSize`, and closes the Citadel client.

When a PR touches `Packages/SSH` or the SSH connect path in `Packages/VirtualMachine`, prove `CitadelSSHClient` against loopback `sshd` on `127.0.0.1` with a throwaway account created for the proof:

- password auth success and failure
- `executeCommand` streaming stdout and stderr
- `executeCommandReturningOutput` under and over the output cap
- `close()` tears the session down

Keep the harness in `/tmp`. Stop `sshd` and delete the throwaway keys and user files after the run. Live guest SSH remains Tier 2.

`SSHConnectingVirtualMachineTests` and `LaunchCommandFailureTests` use fake connections. They prove error mapping, not Citadel or `sshd`.

#### `Packages/GitHub` and `Packages/Networking`

The app builds `NetworkingGitHubClient` with `URLSessionNetworkingService` (`Tartelet/Sources/Composers.swift`). `NetworkingGitHubClient.baseURL` is `https://api.github.com`. Existing tests inject `FakeNetworkingService` / `RoutedNetworkingService`:

```sh
swift test --package-path Packages/GitHub --filter NetworkingGitHubClientTests
swift test --package-path Packages/GitHub --filter NetworkingGitHubJobHistoryClientTests
```

Those tests prove path, query, token-permission body, pagination (`per_page=100`), 403/404/422 mapping, and rate-limit detection (`x-ratelimit-remaining: 0`, `retry-after`, HTTP 429). They do not send HTTP.

`Packages/Networking` has no tests. When a PR touches `URLSessionNetworkingService` or HTTP status handling, serve a loopback HTTP server on `127.0.0.1` and call `URLSessionNetworkingService` with a `URLSession` pointed at that server. Cover 2xx JSON, 4xx, 5xx, and a non-HTTP response. Keep the server in `/tmp` and stop it afterwards.

Do not treat a fake `NetworkingService` as proof that `URLSession` handled a status code.

#### `Packages/History`, `Packages/Settings`, JSON stores, offscreen UI

Real boundary: temporary directories, isolated `UserDefaults` suites, and offscreen `NSHostingView` / `NSWindow` layout.

```sh
swift test --package-path Packages/History --filter FileJobHistoryStoreTests
swift test --package-path Packages/History --filter JobHistoryViewTests
swift test --package-path Packages/History --filter AllocationReviewViewTests
swift test --package-path Packages/Settings --filter AppStorageSettingsStoreTests
swift test --package-path Packages/Settings --filter CapacityReviewSheetTests
swift test --package-path Packages/Settings --filter ManualMachinesSectionTests
swift test --package-path Packages/VirtualMachine --filter FileSlotStoreTests
swift test --package-path Packages/VirtualMachine --filter ManualMachineHostTests
swift test --package-path Packages/VirtualMachine --filter ProcessLauncherHostTests
```

Prove the contracts the code actually implements:

- `FileJobHistoryStore`: temp-dir JSON, atomic replace, directory `0700`, file `0600`, unreadable file moved to `job-history.unreadable.json`.
- `FileSlotStore`: `Slots/plan.json`, `slots.json`, `external-pool.json`; atomic write leaves no temporary file; unknown schema or garbage is `.unreadable`, not `.missing`.
- `FileManualMachineStore` (`ManualMachines/machines.json`) and `FileLauncherMachineStore` (`ManualMachines/launchers.json`): round-trip through a temp file; launcher store still loads a file written before guest names existed.
- `AppStorageSettingsStore`: isolated suite, upgrade from legacy Mac keys, relaunch reads, Linux keys stay independent of the original Mac keys.
- UI tests lay out real SwiftUI in `NSHostingView`. Optional snapshot dirs: `TARTELET_HISTORY_SNAPSHOT_DIR`, `TARTELET_SETTINGS_SNAPSHOT_DIR`. Offscreen layout is Tier 1 evidence. Live menu-bar and Settings interaction is Tier 2.

`ControlServer` is the store that sets the socket folder to `0700` and the socket to `0600`. Assert those modes when a PR touches the control socket.

### Other packages

| Path | Tier 1 proof |
|---|---|
| `Packages/Shell` | Exercised through `ProcessShell` in VirtualMachine data tests. A Shell-only change still needs a real subprocess check (`ProcessLauncherHostTests` or a `/tmp` harness). |
| `Packages/Keychain` | No package tests. Cloud proof can compile the package. Real access-group reads/writes are Tier 2. Ad-hoc `scripts/build-app.sh` drops entitlements on purpose. |
| `Packages/MenuBar` | No package tests. Compile via the signed app build. Live menu-bar interaction is Tier 2. |
| `Packages/Logging`, `Packages/FileSystem` | Compile via dependents and the signed app build. Add a temp-dir check if the PR changes on-disk log or path behavior. |
| `scripts/`, `.github/workflows/` | `scripts/ci/run --only parity,ci-tests` plus the affected step. |
| `swiftgen.yml`, `Localizable.strings`, asset catalogs | SwiftGen drift check. |
| `project.yml`, `Tartelet/`, `TarteletCLI/` | `signed-app-build`, `cli-harness`, then helper `help` and, when CLI behavior changed, the playground commands above. See `docs/cli-harness.md`. |
| `docs/slots.md` | Re-run `slots-check` and confirm documented commands still match `ControlCommands`. |

### Cloud macOS cleanup and telemetry

After the run, report:

- wall-clock time of each command
- peak memory or disk when a build or test run is the claim
- `git status --porcelain` (must be empty unless the proof wrote ignored build products)
- leftover processes: playground `swift test`, loopback `sshd`/`python` HTTP server, fake `tart`, `Tartelet`, `tartelet`

Stop only processes the proof started. Remove `/tmp/slots`, temporary sockets, throwaway sshd files, and derived-data dirs the proof created. Do not delete unrelated host VMs or the operator’s Application Support data.

## 4. Tier 2: Bare-metal final proof (`kern.hv_support = 1`)

Run this tier only on bare-metal Apple Silicon after Tier 1. These checks are the ones a cloud VM cannot prove.

Confirm first:

```sh
sysctl -n kern.hv_support   # must be 1
tart --version
df -h
```

### Irreducible checks

- Real Tart `clone`, `run`, `ip`, guest shutdown, and `delete` for a macOS guest and a Linux guest, using templates already on the isolated host.
- Real `CitadelSSHClient` into a live guest, GitHub runner download and registration, one real job executed to completion, then clean teardown (guest shutdown and `tart delete` of the ephemeral clone).
- Live 2-macOS-seat `tartelet slots` handoff between the pool and role VMs. Apple allows two concurrent macOS guests per host. Linux guests do not take those seats. Follow `docs/slots.md`: a write returns when the plan is saved; `--wait S` re-reads until the generation settles.
- Window activation through `NSRunningApplication` (`TartManualMachineHost` Open), live menu-bar and Settings interaction, Developer ID signing, notarization, and Keychain access group `566MC7D8D4.dk.shape.Tartelet` (`Tartelet/Sources/Composers.swift`, team `566MC7D8D4` in `xcconfigs/General.xcconfig`, entitlement `$(AppIdentifierPrefix)dk.shape.Tartelet`).

A Tier 1 ad-hoc signed `Tartelet.app` does not prove Developer ID, notarization, or the Keychain access group.

### Host isolation and cleanup

- Use an isolated `TART_HOME` for every proof VM. Point Tart and Tartelet at that directory only.
- Never clone, stop, or delete unrelated VMs or production CI runners on the host.
- Name ephemeral proof VMs distinctly and record every name created.
- On success or failure, shut down and `tart delete` every ephemeral proof VM, stop proof `Tartelet` processes, and restore the previous `TART_HOME` if it was changed.
- Report `df -h` free space after cleanup.
- If a guest or runner registration cannot be cleaned up, mark the claim `PARTIALLY PROVEN` or `DISPROVEN` and name the leftover.

## 5. Proof report comment

### The verdict line

Every proof report comment opens with this line, as its first line, one per comment:

```
<!-- agent-proof v1 head=<40-hex head SHA proved> verdict=<proven|partial|disproven|untestable> rest=<deferred|open|-> findings=<n> run=hosted td=<0|1> -->
```

Never edit a posted report. To correct or replace one, post a new comment with its own verdict line.

A merge gate reads this line, not the prose below it, and any finding blocks the merge until the owner rules on it. Write the line only after the run has finished, from what was observed.

| Field | Value |
|---|---|
| `head` | The 40-hex SHA of the PR head that was proved (`git rev-parse HEAD` in the proof checkout). When the PR head moves, the report no longer covers it: post a new one. |
| `verdict` | `proven` for PROVEN. `partial` for PARTIALLY PROVEN. `disproven` for DISPROVEN or any failed claim, apart from the exception in "What counts as a finding". `untestable` when the run could not happen at all (infrastructure, toolchain, quota). An infrastructure failure is never `disproven`. |
| `rest` | Only for `partial`: `deferred` when every unproven claim is a named deferral (see the bare-metal deferrals), `open` when one unproven claim could still be false. Otherwise `-`. |
| `findings` | The number of defects the PR causes or makes worse, never a pre-existing one (see "What counts as a finding"). Equal to the `Findings:` line in the visible part. A `disproven` verdict has at least one, unless the main claim fails only because of a defect under `Fix before switching this on`. |
| `run` | `hosted` for the hosted routine. A local run writes the opaque id its brief gives (lowercase hexadecimal, 8 to 40 characters). |
| `td` | `0` only when no claim or finding of the run concerns tests or docs. Otherwise `1`. When unsure, `1`: a later push that touches only tests or docs skips a new proof only after a `td=0` run (rule 5 in section 1). |

The rubric's `UNTESTABLE (needs bare metal)` describes one claim. When the baseline checks ran and the only unproven claims are bare-metal deferrals, the overall verdict is `partial` with `rest=deferred`. `untestable` is for a run that could exercise nothing.

### Visible part and details

Keep the visible part of the comment to about 25 lines: the verdict line, the verdict, a `Findings: N` line, a claims tally, the main claim, the tier, the head SHA and one line per finding. Add a `Fix before switching this on` heading right below the verdict line, with one line per such defect, and leave it out when there are none. Add a `Pre-existing` heading with one line per pre-existing defect, and leave it out when there are none. Put everything else inside a collapsed `<details>` block, with a blank line after `<summary>` and before `</details>` so the tables render.

### Standard proof report template

```markdown
<!-- agent-proof v1 head=<40-hex head SHA proved> verdict=<proven|partial|disproven|untestable> rest=<deferred|open|-> findings=<n> run=hosted td=<0|1> -->
## Fix before switching this on
- One line per defect no user can reach today, not counted: location, problem, the command run on the head and its output

# Proof report

- Verdict: PROVEN | PARTIALLY PROVEN | DISPROVEN | UNTESTABLE (needs bare metal)
- Findings: N (PR-caused only)
- Claims: N total — P proven, X partially proven, D disproven, U untestable (needs bare metal)
- Main claim:
- Tier run: 1 (cloud macOS, kern.hv_support=0) | 2 (bare-metal host, kern.hv_support=1)
- Head SHA:
- One line per finding: location, problem

## Pre-existing
- One line per defect that behaves the same on the base, not counted: location, problem, how it was shown the same on the base (base SHA, command, result)

<details>
<summary>Details</summary>

## Environment and SHAs
- Host class (cloud macOS VM or bare-metal host; no host names):
- kern.hv_support:
- Xcode / Swift / SwiftLint / XcodeGen / SwiftGen / Tart:
- Base SHA:
- Head SHA:
- Working tree clean at start/end:

## Claim-by-claim
| # | Claim | Evidence (command + observed result) | Verdict |
|---|---|---|---|
| 1 |  |  |  |

## Checks run
| Check | Command | Result | Time | Notes |
|---|---|---|---|---|
| parity, ci-tests, swiftlint | `scripts/ci/run --only parity,ci-tests,swiftlint` |  |  |  |
| package-tests | `scripts/ci/run --only package-tests` |  |  |  |
| slots-check | `scripts/ci/run --only slots-check` |  |  | passed counts vs 15 / 28 |
| signed-app-build | `scripts/ci/run --only signed-app-build` |  |  | app path, codesign, `tartelet help` |
| cli-harness | `scripts/ci/run --only cli-harness` |  |  | shipped helper, envelope, schema contracts |
| swiftgen drift | `swiftgen` + `git diff --exit-code` |  |  | skip if swiftgen missing |
| targeted |  |  |  |  |

Skipped tests:
- name — reason

## Bare-metal deferrals
- Claim — why Tier 1 cannot prove it

## Residual risks / follow-ups
-

</details>
```

Keep the report compact. Quote the failing command output when a claim is `DISPROVEN`. Do not mark a cloud-VM run `PROVEN` for a deferred Tier 2 claim.
