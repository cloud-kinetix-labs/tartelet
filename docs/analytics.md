# Analytics (`analytics job`, `analytics host`, `analytics steps`, `analytics tests`, `analytics cache`, `analytics selective`, `analytics snapshot`, `analytics fleet`, `analytics diagnose`, `analytics autotune`)

Tartelet samples host and runner-VM resources continuously and keeps the samples beside job history. History import also stores each job's name, requested labels, step timings, and a JUnit summary when a job uploaded a test-report artifact. Each Mac can export an analytics snapshot; one local fleet store combines snapshots from every configured host.

## Resource samples

- Samples are taken every **5 seconds**.
- Samples are kept for **28 days**, the same window as job history, and at most 500,000 host samples and 500,000 job samples.
- Sampling runs on its own task. It never waits on admission or a runner start, and it stores no job output, logs or secrets.
- A stored fleet snapshot imported more than **1 hour** ago is stale.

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

When a pool template is opted in, or any repository is opted in, the guest start script sets `TARTELET_ANALYTICS_HOOKS=1` and `TARTELET_HOOKS_INBOX` when it finds the cache share, using the first of these that exists and is on the shared folder (a Linux guest names its file system `com.apple.virtio-fs.automount`; a macOS guest shows an `AppleVirtIOFS` volume in `mount`): `/Volumes/My Shared Files/cache` (macOS), `/mnt/shared/cache` or `/mnt/cache` (Linux, once the share is mounted as described in [Linux virtual machines](linux-virtual-machines.md)), or `/Volumes/cache`. A plain folder with one of those names, or a `cache` folder in the job user's home, is ignored, because Tartelet cannot read a folder that lives only inside the guest. If the inbox path is a link, a file, or cannot be created, the runner still starts and those variables stay unset. The same JSON may be dropped as a `.json` file in that inbox. Guests run untrusted code, so Tartelet opens the inbox folder without following a link and reads and deletes every file relative to that folder. It reads only regular files with safe names of at most 64 KiB, never executes a report, and never writes outside `History/hooks.json`. Links, oversized files and files with unsafe names are deleted unread; empty files and folders are left alone, and none of them stops later reports from being read. If the inbox itself is a link, nothing is read. Secret-named fields, a string value that looks like a token or private key, invalid JSON and missing required fields exit `2` with `malformedReport` and store nothing. If a stored job already has that ID, the report repository must match it, and template opt-in uses that job's runner name. A claimed `template` is used only when no stored job has that ID. Reports older than 28 days are dropped.

`tartelet analytics report` answers after the save has finished. If the analytics store cannot be written, the reply is `accepted` true and `stored` false with reason `saveFailed`: the report is kept in memory, counted by `analytics cache` and `analytics selective`, and lost if the app quits before a later save succeeds. That save writes everything held in memory.

`tartelet analytics cache [--repo R] [--since D]` returns hit rate, restore and save time, size, persistent-cache hit rate, and jobs whose setup steps are slow with a hit rate below 0.5.

`tartelet analytics selective` returns skipped jobs, reduced test runs, estimated time saved, and names repositories that have imported jobs but no selective-execution hook data as unknown.

`analytics report` writes. `analytics cache` and `analytics selective` change nothing. `tartelet schema` describes both commands and the hook report format.

## Fleet snapshots

`tartelet analytics snapshot` exports this host's analytics snapshot: jobs that ran here, queue wait, duration, resource summaries, each job's VM vCPU count and RAM, hourly utilization and idle time, coverage, each pool's size, VM limit and template, and a stable `hostID` for this Mac. Schema version is 1. A snapshot from an older version has no VM size or pool sizes; it still imports, and `analytics diagnose` withholds the advice that needs them. The snapshot includes no secrets.

`tartelet analytics fleet [--group-by repo,workflow,job-name,runner-label,host,hour]` imports a snapshot from this host and from each Mac named in `~/.config/tartelet/hosts.json`, over ssh on the local network. Jobs are matched across hosts by repository and job ID, so a second import does not duplicate them. Each record keeps its originating host. Hours are matched by `hostID` and hour, so a Mac that two names reach counts once, and two Macs that share a localized name stay distinct. The reply has cross-host p50/p90/p95/p99 for queue wait and duration, utilization, idle time and job counts. `--group-by hour` shows demand and queue wait by time of day; `--group-by host` and `--group-by hour` list every host and hour that has capacity, with zero demand where nothing ran. A group that names neither host nor hour has no utilization or idle time of its own, so those fields are null. Each host's last snapshot time and coverage are listed. Host status is `ok`, `unreachable`, `stale`, `unreachableAndStale`, or `nonLocal`. A stored snapshot is stale when it was imported more than an hour ago. Partial fleet data is labelled `partial`. `storageProblem` is null, or says that the fleet store could not be read or saved.

Hosts are asked at the same time. A Mac that does not answer within 30 seconds is stopped and reported `unreachable`, and ssh drops a session that stops answering keepalives. A Mac removed from the hosts file leaves the fleet on the next run, with its jobs and hours. A name in the file that answers with this Mac's own `hostID` is not stored, and a Mac cannot be named `local`, which is this Mac's own name in the fleet. The hosts file is read before the fleet store is written, so a hosts-file error leaves the store unchanged.

A destination outside the local network is not contacted. The check runs `ssh -G` for the destination, so it follows `~/.ssh/config`: a `HostName` that is a private, loopback, link-local or `.local` address is local, and a name that ssh_config maps elsewhere is not. A destination reached through `ProxyJump` or `ProxyCommand` is `nonLocal`, because the route past the first hop is not known, and so is one for which ssh prints no host name. Addresses in 100.64.0.0/10 (carrier-grade NAT and overlay networks) are not the local network.

Job, host, steps, tests, cache, selective, snapshot and diagnose commands are read-only. `analytics report` writes one hook report. `analytics fleet` writes the local fleet store and changes no pool, VM or setting. An unknown job ID exits `2` with `notFound`. A stored job with no samples exits `1` with `noSamples`. A bad `--since` exits `2` with `invalidSince`. A bad `--group-by` exits `2` with `invalidGroupBy`. When the app is not running the command exits `69`.

## Hosts file

Fleet import reads the same local file as `--host`:

```json
{
  "hosts": {
    "studio": {"ssh": "admin@studio.local"},
    "lab": {"ssh": "lab-mac", "tartelet": "/opt/homebrew/bin/tartelet"}
  }
}
```

The app reads the file, not the `tartelet` command, so `TARTELET_HOSTS_FILE` overrides the path only in the environment the app was started with; setting it in the shell that runs `tartelet analytics fleet` has no effect. Snapshot exchange stays on the local network and uses no external hosted service.

## Diagnose

`tartelet analytics diagnose [--since D] [--host H]` returns ranked recommendations as JSON. It is advisory: it reads the stored fleet store, this Mac's job history and its hook reports, and changes nothing. It contacts no Mac and imports nothing, so run `analytics fleet` first for fresh fleet data. It reads the stores as saved, once any pending save finishes, without loading them: the reply depends on the files as they are now, not on what the app found when it last loaded them. So it saves nothing, expires nothing, leaves an unreadable store where it is, and does not drain the hook inbox. `--since` defaults to `28d`, the retention window, and a longer window is cut to it.

Each recommendation has:

- `type` and `target`: the host, pool, repository, workflow, job name, cache key or hours it is about;
- `summary` and `evidence`: the numbers behind it, as `{metric, value}`;
- `confidence`: 0.25 to 1;
- `estimatedQueueWaitChange` and `estimatedUtilizationChange`: `{metric, current, estimated, change}`, or null when no defensible estimate exists;
- `estimatedSavedSeconds`: queue or runner seconds the change would have saved over the window, or null;
- `changes`: what would change, from and to;
- `apply`: the route (`settings set`, `allocation apply` or `workflow PR`), the fleet name of the Mac to run it on, the settings keys it changes, and the command. A `TEMPLATE` placeholder stands for a template you prepare; Tartelet has no setting for VM size, which comes from the template.

Recommendations are ranked by confidence, then by estimated seconds saved, then by type and target. Confidence is half sample size (from the type's minimum to three times it) and half signal strength (how far past its threshold), capped where the evidence is indirect.

| Type | Reads | Recommends when | Route |
|---|---|---|---|
| `vmRightSize` | fleet store | A host, pool and VM size with 10 or more jobs peaks (p90 of each job's p95 CPU) at 40% or less of its vCPUs, or 90% or more; or, where 10 or more of those jobs read the VM's memory, the VM process peaks at 50% or less of RAM of 8 GiB or more, or 90% or more. Shrinking targets 70% CPU and 1.3× the largest memory peak; growing adds half again. Host memory pressure is reported as evidence but never grows a VM, because a bigger VM would add to it. | `settings set <pool>.template` |
| `poolRebalance` | fleet store | A pool with 20 or more jobs on Macs that report their pool sizes waits 120 s or more at p90. A Mac below that pool's VM limit with 10 or more of its own jobs waiting 120 s or more, and 10 or more jobs of its other pool waiting 10 s or less, gets `allocation apply`; that review picks the counts, so its estimates are null. Otherwise the least busy fresh Mac averaging 40% or less over three or more days of readings, with that pool's template and room under its VM limit, gets one more VM; queue wait and pool busy time are estimated to scale with pool size. With `--host`, only that Mac is a candidate. | `allocation apply`, or `settings set <pool>.count` |
| `timeOfDayShift` | fleet store | Three or more days of hourly readings and 30 or more jobs; an hour with 5 or more jobs waiting 120 s or more at p90, and hours below 30% busy with quiet queues. Names the workflow with the most jobs queued in the busy hours, counting only hours where its own jobs waited 120 s or more at p90, and names those hours alone. Capped at 0.6, because whether it runs on a schedule is not known. | workflow PR |
| `redundantCI` | job history | The same named job of the same workflow starts again from a different run within 120 s, 3 or more times, counting only completed runs that were not cancelled or skipped. Capped at 0.6, because history keeps no commit, so two quick pushes look the same as a duplicate trigger. | workflow PR |
| `selectiveTests` | job history, hook reports | A repository with 10 or more jobs whose JUnit reports hold at least one test passes every test in 90% or more of them and sends no selective-execution reports. Capped at 0.7. | workflow PR |
| `cacheKey` | hook reports | A cache key with 10 or more reports hits less than half the time. | workflow PR |
| `preinstalledTemplate` | hook reports, job history | A cache key with 10 or more reports hits 80% or more of the time, takes 30 s or more at p50 to restore, and is not persistent; the pool comes from 5 or more of its jobs in this Mac's job history, and without them the type is withheld. | `settings set <pool>.template` |

`coverage` lists every type once, as `recommended`, `noFinding` (enough data, nothing past a threshold), or `withheld` with a reason:

| Reason | Meaning |
|---|---|
| `noFleetData` | The fleet store is empty, or has no snapshot for `--host`. |
| `fleetStoreUnreadable` | The fleet store could not be read; `storageProblem` says why. |
| `jobHistoryUnreadable` | This Mac's saved job history cannot be read. Tartelet moves the file aside to `job-history.unreadable.json` when it loads job history; `tartelet history import` then reads the jobs again. |
| `hookStoreUnreadable` | This Mac's saved hook reports cannot be read. Tartelet moves the file aside to `hooks.unreadable.json` when it loads hook reports, as any other analytics command does. `selectiveTests` is withheld for this too, because a repository that already reports selective execution would look like one that does not. |
| `staleFleetData` | No host, or not the `--host` one, has a snapshot imported within the last hour. |
| `noVMSpec` | No job in the window has CPU samples with its VM's vCPU count and RAM. |
| `noPoolCounts` | No fresh snapshot carries its pool sizes. |
| `tooFewJobs`, `tooFewDays`, `tooFewReports` | Below the type's minimum. |
| `noJobHistory` | No imported job falls in the window, or too few to name the pool of a cache that would qualify for a template. |
| `noTestData` | No job in the window uploaded a JUnit report with at least one test. |
| `noHookData` | No cache hook report falls in the window. |
| `localDataOnly` | `--host` names another Mac; job history and hook reports are kept per Mac. |

Only hosts whose snapshot is fresh are used; `hosts` lists each with its status and whether it was used. `--host` filters by fleet name: `local` for this Mac, or a name `analytics fleet` stored. Two names that reach the same Mac (the same `hostID`) count it once, under `local` when that is one of them and otherwise under the first name; `--host` with either name diagnoses that Mac, and both are listed as used. `storageProblem` is null, or says which of the fleet store, job history and hook reports could not be read. Unlike `vm exec --host`, it is not sent over ssh. Given the same stored data, `--since`, `--host` and moment, the reply is the same, byte for byte; the window and freshness are measured back from the current time, so a host turns stale an hour after its import. A bad `--since` exits `2` with `invalidSince`. An unknown `--host` exits `2` with `unknownHost`. When the app is not running the command exits `69`.

## Auto-tuning

`tartelet analytics autotune status|enable|disable|run [--dry-run]` is an opt-in controller that applies `diagnose`'s `poolRebalance` and `vmRightSize` advice for this Mac. It is off by default; `analytics autotune enable` or `settings set autotune.enabled true` turns it on, and the app then runs one pass every 15 minutes. `run` makes a pass now; `run --dry-run` reports the decisions a pass would make, on or off, and changes, saves and records nothing. A dry run's decisions keep the action a real pass would take (`changed`, `rolledBack`, `cancelled`); their `detail` says what a run would do and ends "Dry run: nothing was changed." Where a run would write a setting, a dry run asks `settings set --dry-run` instead, so a write a real run would have refused, such as a template rollback while that pool runs, is reported as the same `skipped`/`refused`.

Guardrails are settings, and a value without limits is never changed:

| Key | Takes | Default |
|---|---|---|
| `autotune.enabled` | true or false | false |
| `autotune.macOS.count`, `autotune.linux.count` | `MIN-MAX` within the pool's maximum (2 for macOS, the guest limit), or empty | empty |
| `autotune.vcpus`, `autotune.memoryGiB` | `MIN-MAX`, or empty | empty |
| `autotune.templates` | comma-separated templates a VM size change may switch to | empty |
| `autotune.cooldown`, `autotune.holdout` | a duration from `1m` to `90d`, such as `30m`, `6h`, `2d` | `24h` |
| `autotune.regressionPercent` | 1 to 1000 | 50 |
| `autotune.minimumConfidence` | 0 to 100, in percent | 50 |

A pass:

1. Off, it only cancels a change in its holdout, which keeps its values and is no longer judged. `disable` does the same at once.
2. With a change whose holdout has ended, it runs `history import` (a dry run reads the jobs already stored). When the import fails or job history cannot be read, the change stays in its holdout and is judged on a later run (`historyUnavailable`). It then compares this Mac's finished jobs of the changed pool during the holdout with the same length of time before the change, and rolls back through `settings set` when:
   - queue wait at p75 is worse by more than `autotune.regressionPercent` (waits under 60 s count as 60 s, so a quiet pool never reads as a regression);
   - or the failure rate, counting `failure`, `timed_out` and `startup_failure`, is worse by more than that (rates under 5% count as 5%) and at least 3 more jobs failed than the earlier rate predicts;
   - or 20 or more jobs finished before the change, and fewer than 20 and fewer than a quarter as many during the holdout (`throughputDrop`), which is how a pool that stopped taking jobs shows.

   Otherwise fewer than 20 jobs on either side keeps the change as `insufficientEvidence`. A rollback restores the exact value the controller changed from, even when that value was outside the limits. A value someone changed since is left alone (`changedSince`), and so is a previous value the limits allowed when the change was made but forbid now, because someone tightened them during the holdout (`outsideLimits`). On a template change, jobs on the runners named after either template count as this Mac's, so the period before the change is judged too. The rollback saves its block before it writes the setting, so a crash between the two can never re-apply the rejected value; when that save fails nothing changes (`stateUnwritable`). A rolled-back value is not applied again until `analytics autotune enable` runs. A template rollback cannot be written while that pool runs, so it is retried on each pass until the pool stops. While a holdout runs, nothing else changes.

   Why these defaults: below 20 jobs, a high percentile is just the slowest one or two jobs, so a single outlier would decide. The 75th percentile over 20 or more needs a quarter of the jobs to slow down. A 50% margin and a 3-job failure minimum keep one unrelated red build from rolling a change back and blocking it.
3. Otherwise it reads `diagnose --host local` (with this Mac's own snapshot taken in memory when the stored one is missing or stale) and takes the highest-ranked recommendation that passes every check: its Mac is this one, its confidence reaches `autotune.minimumConfidence`, the target has limits, the value it starts from is the current setting, the clamped value moves the way the advice does (a value below or above the limits moves to the nearest limit, even past the advice, because the limits are the operator's floor and ceiling), the target is out of its cooldown, no rollback rejected that value, and the host capacity check, which includes the macOS guest limit, admits the result. Right before the write it reads the `autotune.*` settings and the target's value again and skips when either changed during the pass (`limitsChanged`, `staleAdvice`). The capacity check is the one a start makes, over the VMs running now plus those the change adds. The controller saves its state, with the new holdout, before it writes the setting; when that save fails nothing changes (`stateUnwritable`). At most one change per pass.

A pool count is written with `settings set <pool>.count`. A same-host pool mix takes both counts from `allocation apply`'s review, each inside its limits as given. VM size comes from the template, so a size change switches `<pool>.template` to a template in `autotune.templates` whose vCPUs and memory equal the clamped advice, and only while that pool is stopped; otherwise it is skipped with `noMatchingTemplate` or `poolRunning`.

Every decision goes into `tartelet audit` as command `analytics autotune`, caller `autotune`, outcome `changed`, `skipped`, `kept`, `rolledBack` or `cancelled`, with its `reason`, `detail` and `evidence`; its arguments are each target's key, old and new value. A skip is recorded again only when its reason changes, so a quiet controller does not crowd out other writes. `status` shows the guardrails, the change in its holdout, the last decision, each target's cooldown, rejected values, and `nextEligibleAt`: the end of the holdout, the earliest cooldown end when every limited target is cooling down, or null when it may act now.

`run` exits `1` with `disabled` while off, `busy` while another writing pass decides, and `stateUnreadable` when the controller's state file cannot be read; in each case nothing changes. A dry run never makes another run busy. `disable` always turns the controller off, even when its state file cannot be read. A timed pass records an unreadable state file in `audit` once. Bad guardrail values exit `2` with `invalidValue` from `settings set`.
