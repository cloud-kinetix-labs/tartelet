# Resource telemetry (`analytics job`, `analytics host`)

Tartelet samples host and runner-VM resources continuously and keeps the samples beside job history.

## Interval and retention

- Samples are taken every **5 seconds**.
- Samples are kept for **28 days**, the same window as job history, and at most 500,000 host samples and 500,000 job samples.
- Sampling runs on its own task. It never waits on admission or a runner start, and it stores no job output, logs or secrets.

Host samples are taken whether or not a job is running. While a runner VM is executing, Tartelet also records per-job and per-VM samples of CPU, memory, swap, disk I/O and network I/O, any out-of-memory event, and the VM's vCPU and RAM. Each sample is linked to the job, runner, pool and host it belongs to. A metric that could not be read is stored and reported as unavailable (`null`), never as zero.

## Commands

`tartelet analytics job <job-id>` returns the job's summary: p50/p90/p95/p99 CPU, peak memory, disk and network I/O totals, out-of-memory events, the VM spec, sample count and coverage. `--series` adds the time series.

`tartelet analytics host [--since <duration>]` returns host utilization, idle time and queue depth summaries and the series for the window. `--since` takes `30s`, `5m`, `1h` or `7d` and defaults to `1h`.

Both commands are read-only. An unknown job ID exits `2` with `notFound`. A stored job with no samples exits `1` with `noSamples`. A bad `--since` exits `2` with `invalidSince`. When the app is not running the command exits `69`.
