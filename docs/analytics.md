# Analytics (`analytics job`, `analytics host`, `analytics steps`, `analytics tests`, `analytics cache`, `analytics selective`)

Tartelet samples host and runner-VM resources continuously and keeps the samples beside job history. History import also stores each job's name, step timings, and a JUnit summary when a job uploaded a test-report artifact.

## Resource samples

- Samples are taken every **5 seconds**.
- Samples are kept for **28 days**, the same window as job history, and at most 500,000 host samples and 500,000 job samples.
- Sampling runs on its own task. It never waits on admission or a runner start, and it stores no job output, logs or secrets.

Host samples are taken whether or not a job is running. While a runner VM is executing, Tartelet also records per-job and per-VM samples of CPU, memory, swap, disk I/O and network I/O, any out-of-memory event, and the VM's vCPU and RAM. Each sample is linked to the job, runner, pool and host it belongs to. A metric that could not be read is stored and reported as unavailable (`null`), never as zero.

## Job steps, tests and wait

`tartelet history import` records each job's name and each step's name, number, status, conclusion, start, end and duration. Re-importing updates the same attempt in place and does not duplicate jobs or steps.

When a job has a JUnit XML report as a workflow artifact, import records total, passed, failed and skipped tests, the failing test names, and the slowest tests with durations. Failure messages and the XML body are discarded. Jobs without a matching artifact are marked as having no test data.

Each job's delay is split into:

- **upstream** wait on earlier jobs in the same workflow run, measured from the run's first job creation to this job's creation;
- **queue** wait for a runner in the pool;
- **provisioning** overhead of VM clone, boot and readiness, from this host's lifecycle events.

A part that cannot be determined is unknown, with a reason. Import stays read-only on GitHub, never changes runners, and never stores secrets or raw log bodies.

## Commands

`tartelet analytics job <job-id>` returns the job's summary: p50/p90/p95/p99 CPU, peak memory, disk and network I/O totals, out-of-memory events, the VM spec, sample count and coverage. `--series` adds the time series.

`tartelet analytics host [--since <duration>]` returns host utilization, idle time and queue depth summaries and the series for the window. `--since` takes `30s`, `5m`, `1h` or `7d` and defaults to `1h`.

`tartelet analytics steps [--repo R] [--workflow W] [--job-name N] [--since D]` returns per-step duration p50/p90, share of job time, and flags the slowest steps. It also returns wait decomposition totals and p50/p90 per pool.

`tartelet analytics tests` takes the same filters and returns failure counts, repeatedly failing tests, the slowest tests across runs, and the same wait decomposition.

The resource, step and test commands are read-only. An unknown job ID exits `2` with `notFound`. A stored job with no samples exits `1` with `noSamples`. A bad `--since` exits `2` with `invalidSince`. When the app is not running the command exits `69`.

## Cache and selective-execution hooks

Hooks are off by default. `analytics.hooks.repositories` and `analytics.hooks.templates` opt repositories or runner templates in. Empty lists collect nothing, and a leftover report step does not fail the job: `tartelet analytics report` then returns `accepted` false with reason `hooksDisabled`.

A workflow step or runner hook submits one JSON object on standard input:

```sh
tartelet settings set analytics.hooks.repositories example-org/app
printf '%s\n' '{"kind":"cache","repository":"example-org/app","jobID":81,"key":"npm","result":"hit","sizeBytes":1024,"restoreSeconds":1.5,"saveSeconds":0.4,"persistent":false,"step":2}' \
  | tartelet analytics report
```

A cache report needs `kind` `cache`, `repository`, `jobID`, `key`, `result` `hit`/`partial`/`miss`, `sizeBytes`, `restoreSeconds`, `saveSeconds` and `persistent`. A selective-execution report needs `kind` `selective`, `repository`, `jobID` and `outcome` `skipped` or `reduced`. A reduced run also needs `testsRun` and `testsSkipped`. Optional fields are `step`, `stepName`, `template` and `estimatedSavedSeconds`.

Numbers have limits, and a report outside them is refused: `jobID` up to 2^53 − 1, `step` up to 10,000, `sizeBytes` up to 100 TB (100,000,000,000,000), `restoreSeconds`, `saveSeconds` and `estimatedSavedSeconds` up to 10,000,000 seconds, and `testsRun` and `testsSkipped` up to 1,000,000,000.

When a pool template is opted in, or any repository is opted in, the guest start script sets `TARTELET_ANALYTICS_HOOKS=1` and `TARTELET_HOOKS_INBOX` if the cache share is mounted. If the inbox path is a link, a file, or cannot be created, the runner still starts and those variables stay unset. The same JSON may be dropped as a `.json` file in that inbox. Guests run untrusted code, so Tartelet opens the inbox folder without following a link and reads and deletes every file relative to that folder. It reads only regular files with safe names of at most 64 KiB, never executes a report, and never writes outside `History/hooks.json`. Links, oversized files and files with unsafe names are deleted unread; empty files and folders are left alone, and none of them stops later reports from being read. If the inbox itself is a link, nothing is read. Secret-named fields, a string value that looks like a token or private key, invalid JSON and missing required fields exit `2` with `malformedReport` and store nothing. If a stored job already has that ID, the report repository must match it, and template opt-in uses that job's runner name. A claimed `template` is used only when no stored job has that ID. Reports older than 28 days are dropped.

`tartelet analytics cache [--repo R] [--since D]` returns hit rate, restore and save time, size, persistent-cache hit rate, and jobs whose setup steps are slow with a hit rate below 0.5.

`tartelet analytics selective` returns skipped jobs, reduced test runs, estimated time saved, and names repositories that have imported jobs but no selective-execution hook data as unknown.

`analytics report` writes. `analytics cache` and `analytics selective` change nothing. `tartelet schema` describes both commands and the hook report format.
