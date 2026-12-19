# Analytics (`analytics job`, `analytics host`, `analytics steps`, `analytics tests`)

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

All four commands are read-only. An unknown job ID exits `2` with `notFound`. A stored job with no samples exits `1` with `noSamples`. A bad `--since` exits `2` with `invalidSince`. When the app is not running the command exits `69`.
