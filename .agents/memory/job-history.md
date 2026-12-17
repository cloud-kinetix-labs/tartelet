# Job history (runner pools)

Package `Packages/History`: `HistoryDomain` (ledger, import, report, `JobHistory` model), `HistoryData`
(`FileJobHistoryStore`), `HistoryUI` (`JobHistoryView`). `Composers.jobHistory` is the production instance;
`AppDelegate` loads it at launch and every fleet reports through `VirtualMachineFleet(recordLifecycle:)`.

## What is collected and kept

- Lifecycle events per pool and slot (`VirtualMachineLifecycleEvent`): fleet start/stop, held (with reasons),
  admitted, clone failed, started, exited, deleted. Stamped locally; never sent anywhere.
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
  running) is a discontinuity and the gap counts as offline. Resource peaks (pressure, swap, disk growth) are not
  measured; held reasons are the only resource evidence.

## Tests

- `swift test --package-path Packages/History`. `JobHistoryImportTests` replays an anonymized copy of a private
  129-row sample (`Fixtures/anonymized-sample.json`: invented IDs, labels, workers and dates) and must give
  macOS 31 jobs / 5.91 h / 4m 34s / 14m 12s and Linux 43 / 3.38 h / 5m 22s / 21m 43s.
- `TARTELET_HISTORY_SNAPSHOT_DIR=<dir>` makes `JobHistoryViewTests` write light/dark PNGs of synthetic data at
  650 and 600 points wide.
- Test JWT keys are generated per run; about one in 300 is rejected by Swift-JWT, so the helper keeps one that signs.

## Not yet in the UI

`JobHistoryView(history: Composers.jobHistory)` is not inserted anywhere. It belongs as a History tab of the
capacity review sheet from ticket 04 (`CapacityReviewTab`), which needs `HistoryUI` added to `SettingsUI`'s
dependencies and `JobHistory` passed down from `SettingsScene`.
