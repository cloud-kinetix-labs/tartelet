# Job history (runner pools)

Package `Packages/History`: `HistoryDomain` (ledger, import, report, `JobHistory` model), `HistoryData`
(`FileJobHistoryStore`), `HistoryUI` (`JobHistoryView`). `Composers.jobHistory` is the production instance;
`AppDelegate` loads it at launch and every fleet reports through `VirtualMachineFleet(recordLifecycle:)`.

## What is collected and kept

- Lifecycle events per pool and slot (`VirtualMachineLifecycleEvent`): fleet start/stop, held (with reasons),
  admitted, clone failed, started, runner launched, exited, deleted. Stamped locally; never sent anywhere.
  `runnerLaunched` comes from `GitHubActionsRunnerSSHConnectionHandler(didLaunchRunner:)` after the guest's launch
  acknowledgement; registration is still proved only by a job GitHub assigns.
- Resource samples: `HostCapacityAdmission(observeSnapshot:)` hands every snapshot admission reads before a start to
  `JobHistory.recordResources(ResourceSample(_:))`. Kept as hourly peaks (`ResourceHour`: worst pressure, swap, largest
  managed clone growth per pool, unmeasured clones), saved only when a peak or the hour changes. Estimates (`read`)
  are never sampled. These are lower bounds at starts, never complete peaks, and the pane says so.
- GitHub job attempts, only on Import from the History pane: repository, job/run IDs, attempt, workflow name,
  labels-derived pool, status/conclusion, created/started/completed, runner name. No job name, steps, logs,
  commit, arguments or tokens. Jobs no pool can take are dropped.
- File: `~/Library/Application Support/<bundle id>/History/job-history.json`, mode 0600, rewritten atomically.
- Rolling 28 days. Expiry keeps jobs still running across the boundary and the last lifecycle event per pool and
  slot before it (the initial state). Hard caps: 50,000 jobs and 50,000 lifecycle events.

## Access

- The import token is downscoped to `actions:read` + `metadata:read`. An installation without Actions read gets
  a 422 and the pane says "cannot read Actions"; nothing is widened and runners are unaffected.
- Repo scope reads the configured repository; organization scope reads `GET /installation/repositories`.

## Data limits (shown in the pane as missing evidence)

- Delays are creation-to-start. GitHub has no eligibility time, so waits on `needs:` count as delay.
- The runs search returns at most 1,000 runs; a truncated repository's coverage starts at its oldest read job.
- Re-imports re-read from a day before coverage ended (or the oldest unfinished job), because a re-run keeps its
  run's creation date. Re-runs older than that are missed.
- Pool attribution is fixed at import from the labels and runner names configured then. Jobs whose labels fit
  both pools are counted in neither.
- Figures cover only the period every participating repository was read completely (`report.coverage`).
- Availability exists only since `recordingSince`. A fleet start without a recorded stop (quit or crash while
  running) is a discontinuity and the gap counts as offline. Per pool the pane shows starts and medians of
  provisioning (admitted → started), readiness (started → runner launched), recycle (exited → deleted), guests that
  exited without a confirmed runner and hours not running.

## Tests

- `swift test --package-path Packages/History`. `JobHistoryImportTests` replays an anonymized copy of a private
  129-row sample (`Fixtures/anonymized-sample.json`: invented IDs, labels, workers and dates) and must give
  macOS 31 jobs / 5.91 h / 4m 34s / 14m 12s and Linux 43 / 3.38 h / 5m 22s / 21m 43s.
- `TARTELET_HISTORY_SNAPSHOT_DIR=<dir>` makes `JobHistoryViewTests` write light/dark PNGs of synthetic data at
  the sheet's 600-point width. `TARTELET_SETTINGS_SNAPSHOT_DIR=<dir>` makes `SettingsUITests` write the review
  sheet's History section and the Virtual Machines tab (650 × 450) from an isolated defaults suite and offline history.
- Pressing SwiftUI buttons through `accessibilityPerformPress` does not work under `swift test` (the hosted
  accessibility tree stays empty), so Cancel, Use and the SSH popover are not driven by tests.
- Test JWT keys are generated per run; about one in 300 is rejected by Swift-JWT, so the helper keeps one that signs.

## Where it shows

The History section is the fourth tab (`CapacityReviewTab.history`) of the Review Estimate sheet. `SettingsScene`
takes `jobHistory:` and puts it in the environment; `CapacityEstimateSection` passes it into the sheet, which shows
`JobHistoryView` in a `ScrollView` so its title, picker and Cancel/Use footer stay fixed. The sheet opens only when an
estimate can be read (a readable template), so history is not reachable before a template is chosen.
