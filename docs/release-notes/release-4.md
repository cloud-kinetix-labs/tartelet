# Release 4 — Multi-Mac Runner Analytics & Advisory Tuning

An operator or agent can now see where a job's time and a Mac's capacity go, across every Mac in the local pool, and ask for ranked advice on what to change. All of it stays on the local network, and nothing in this release changes a pool, a VM, a setting or a workflow: the advice comes back as JSON for a person or an agent to act on.

Milestone: Release 4, issues #76–#80.

## What's new

- **Resource samples (#76).** Tartelet samples the host and every runner VM that is executing a job, every 5 seconds, and keeps the samples for 28 days beside job history. `tartelet analytics job <job-id>` returns p50/p90/p95/p99 CPU, peak memory, disk and network I/O totals, out-of-memory events, the VM's vCPUs and RAM, and how many samples back it; `--series` adds the time series. `tartelet analytics host [--since <duration>]` returns host utilization, idle time and queue depth, including periods with no job running. A metric that could not be read is `null`, never zero.
- **Step timings, tests and wait (#77).** `tartelet history import` now also records each job's name, its steps with start, end and duration, and, when a job uploaded a JUnit XML artifact, test counts, failing test names and the slowest tests. Each job's delay is split into upstream wait, runner-pool queue wait and VM clone, boot and readiness overhead, with a reason when a part is unknown. `tartelet analytics steps` and `tartelet analytics tests` filter by `--repo`, `--workflow`, `--job-name` and `--since`.
- **Cache and selective-execution hooks (#78).** A workflow step or runner image can report a cache hit or miss, or a skipped or reduced test run, to the Mac it ran on. Hooks are off until `analytics.hooks.repositories` or `analytics.hooks.templates` opts a repository or template in. `tartelet analytics report` takes one JSON report on standard input; `tartelet analytics cache` and `tartelet analytics selective` summarize what was reported.
- **A fleet of Macs in one view (#79).** `tartelet analytics snapshot` exports this Mac's analytics. `tartelet analytics fleet` imports a snapshot from this Mac and from each Mac named in the hosts file, over ssh, and returns cross-host p50/p90/p95/p99 for queue wait and duration, utilization, idle time and job counts. `--group-by` takes `repo`, `workflow`, `job-name`, `runner-label`, `host` and `hour`, so peak hours show up. A Mac that does not answer, or whose snapshot is old, is listed with its status instead of being dropped.
- **Advisory recommendations (#80).** `tartelet analytics diagnose` reads the fleet store, this Mac's job history and its hook reports and returns ranked recommendations: VM right-sizing, pool-mix rebalancing, time-of-day shifts, duplicate CI runs, selective-test candidates, cache keys and preinstalled templates. Each has its evidence, a confidence, estimated queue-wait and utilization changes, and how it could be applied: `settings set`, `allocation apply` or a workflow pull request ([Analytics](../analytics.md)).

## Try it

Job and host data, and step and test summaries from the jobs `history import` stores. `--since` takes `30s`, `5m`, `1h` or `7d`:

```sh
tartelet history import --wait 120
tartelet analytics host --since 1h
tartelet analytics job 1234567890
tartelet analytics job 1234567890 --series
tartelet analytics steps --repo example-org/app --workflow CI --since 7d
tartelet analytics tests --repo example-org/app --since 7d
```

Cache hooks, off until a repository is opted in:

```sh
tartelet settings set analytics.hooks.repositories example-org/app
printf '%s\n' '{"kind":"cache","repository":"example-org/app","jobID":81,"key":"npm","result":"hit","sizeBytes":1024,"restoreSeconds":1.5,"saveSeconds":0.4,"persistent":false,"step":2}' \
  | tartelet analytics report
tartelet analytics cache --repo example-org/app --since 7d
tartelet analytics selective
```

A guest can also drop the same JSON as a `.json` file in the inbox that `TARTELET_HOOKS_INBOX` names in the job's environment, a `tartelet-hooks` folder in the cache share ([Analytics](../analytics.md#cache-and-selective-execution-hooks)).

The fleet reads Macs from `~/.config/tartelet/hosts.json`, the same file `--host` uses:

```json
{
  "hosts": {
    "studio": {"ssh": "admin@studio.local"},
    "lab": {"ssh": "lab-mac", "tartelet": "/opt/homebrew/bin/tartelet"}
  }
}
```

```sh
tartelet analytics snapshot
tartelet analytics fleet
tartelet analytics fleet --group-by host,hour
tartelet analytics diagnose --since 7d
tartelet analytics diagnose --host local
```

`diagnose` contacts no Mac and imports nothing, so run `analytics fleet` first for fresh fleet data.

## Safety & compatibility

**Exit codes.** The earlier tables still hold. New in this release:

| Exit | Code | When |
|---|---|---|
| 1 | `noSamples` | `analytics job`: the job is stored but no samples were recorded for it |
| 1 | `stdinTooLarge` | `analytics report`: the report is over 1 MiB, so it was not read |
| 2 | `notFound` | `analytics job`: no stored job has that ID |
| 2 | `invalidSince` | `analytics host`, `steps`, `tests`, `cache` or `diagnose` with a `--since` that is not a duration |
| 2 | `invalidGroupBy` | `analytics fleet` with a `--group-by` outside the six keys |
| 2 | `hostsFile` | `analytics fleet`: the hosts file could not be read. The fleet store is left as it was |
| 2 | `unknownHost` | `analytics diagnose --host` names no Mac in the fleet store |
| 2 | `malformedReport` | `analytics report`: invalid JSON, a missing required field, a number past its limit, a secret-named field or a string that looks like a token. Nothing is stored |
| 77 | `readOnly` | `analytics report` or `analytics fleet` from a caller with read-only access |
| 69 | `not-running` | Any `analytics` command, because every one needs the app |

**Read-only versus owner access.** A caller granted read-only access may run `analytics job`, `host`, `steps`, `tests`, `cache`, `selective`, `snapshot` and `diagnose`, and gets the owner's results. `analytics report` and `analytics fleet` write, so they are refused with exit 77, as is `history import` ([Read-only control access](../control-access.md)).

**What it never changes.**

- Every read command changes nothing. `diagnose` reads the stores as saved: it saves nothing, expires nothing, contacts no Mac and imports nothing, and the same stored data, `--since`, `--host` and moment give byte-identical output.
- `analytics fleet` writes only the local fleet store. It changes no pool, VM or setting.
- `analytics report` writes one hook report to `History/hooks.json`. A leftover report step in a workflow does not fail the job: with hooks off it returns `accepted` false with reason `hooksDisabled`.
- Sampling runs on its own task and never waits on a runner start. No job output, logs or secrets are stored: not by sampling, not by `history import`, which stays read-only on GitHub and drops failure messages and XML bodies, and not in a snapshot.
- Hook reports are data, never commands. The guest inbox is opened without following a link, and only regular files with safe names up to 64 KiB are read and deleted. A report is never executed and nothing is written outside the analytics store. If the inbox cannot be set up, the runner still starts.

**Retention.** Samples and hook reports are kept for 28 days, with at most 500,000 host samples and 500,000 job samples. A fleet snapshot imported more than an hour ago is `stale`.

**The fleet stays local.** `analytics fleet` runs `ssh -G` for each destination and contacts only a private, loopback, link-local or `.local` address. A route through `ProxyJump` or `ProxyCommand`, an address in 100.64.0.0/10, and a destination for which ssh prints no host name are `nonLocal` and not contacted. Hosts are asked at the same time, a Mac that has not answered in 30 seconds is `unreachable`, and partial results are labelled `partial`.

**Compatibility.** History written before this release still loads without job names, steps or test data. A snapshot from an older version still imports; `diagnose` withholds the advice that needs the VM sizes and pool sizes it lacks.

**Limits that remain.**

- Job history and hook reports are kept per Mac. `diagnose --host` for another Mac therefore withholds the types that need them (`localDataOnly`).
- `diagnose` withholds a type, with a reason, when its data is missing, stale or too thin. Its thresholds and the confidence formula are first estimates and have not been tuned on real fleet data.
- Tartelet has no setting for VM size, so a right-sizing recommendation names a template you prepare.
- Hook variables reach a Linux guest only once the cache share is mounted as described in [Linux virtual machines](../linux-virtual-machines.md); a plain folder with the same name does not turn hooks on.
- The automated checks use the stand-ins described in [Release 1](release-1.md#safety--compatibility), plus a fake resource sampler, GitHub jobs and artifacts served from a stand-in, other fleet Macs that are in-process servers behind a stand-in `ssh`, and a start script run against fixtures that print what each guest type prints. A run with real guests, a real ssh hop between Macs and real job load is still yours to do.
