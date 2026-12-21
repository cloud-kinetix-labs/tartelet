# Recommended VM layout

A Mac stays easy to reason about when its VMs are few and named for what they do. Tartelet states one convention and builds it into the command line: `tartelet help layout` prints it, `tartelet schema` carries it as JSON, `tartelet mcp serve` hands it to a connecting agent, `tartelet layout check` compares a Mac against it, and `tartelet layout plan --dry-run` lists the steps that would reach it. A name is never refused: the convention is advice, and an old name only earns a hint.

## Names

```
<role>-<os>-<NN>
```

| Part | Values |
|---|---|
| `role` | `dev`, `ci` or `agt` |
| `os` | `mac` (macOS) or `lnx` (Linux) |
| `NN` | two digits, such as `01` |

Examples: `dev-lnx-01`, `ci-mac-01`, `agt-lnx-01`. A ci template's per-job copies are named `<template>-<n>`, such as `ci-mac-01-1`. Tartelet makes those itself, and a copy is never judged against the convention.

## The minimal layout

| VM | Used for |
|---|---|
| One `dev-` VM | Interactive coding, coding agents, and local services in containers. Parallel agent branches are isolated with git worktrees or containers inside it |
| One `ci-` template | Its per-job copies (`<template>-<n>`) do build, test, e2e and proof runs. Each copy is a clean room that catches "works on my machine" bugs |
| An `agt-` VM | Only for autonomous agents that must not see the operator's SSH keys or dotfiles. Most Macs have none |

Three roles are the whole set. More VMs than that are usually one VM too many: a second dev VM is a second place for state to drift.

## macOS seats

Apple lets a Mac run two macOS guests at once. One `dev-mac` plus one `ci-mac` copy fills a Mac. Linux guests do not count toward the two. A layout that needs a third macOS VM to run puts the extra one on Linux, or does without it. [Splitting a Mac's macOS seats](slots.md) covers how roles and the runner pool share the two seats.

## Commands

```sh
tartelet help layout
tartelet layout check
tartelet layout plan --dry-run
tartelet layout size
```

| Command | Writes | What it does |
|---|---|---|
| `help layout` | no | Prints the convention. Answered by the command itself, so it works while the app is closed |
| `layout check` | no | Reports this Mac's VM names against the convention, the roles it lacks, and its macOS seats |
| `layout size` | no | Proposes a starting split of this Mac between dev and CI, from the host, the pools and the history. See [Size a new Mac](#size-a-new-mac) |
| `layout plan --dry-run` | no | Lists the renames and new VMs that would reach the minimal layout. It writes nothing; there is no write mode yet, and `layout plan` without `--dry-run` is a usage error |

`tartelet schema` lists both commands with their result schema, error schema and error codes. `schema` also carries the convention itself under `layout`, and `help layout` returns it under `layout` next to the text. Both commands are MCP tools (`layout_check`, `layout_plan` with `dryRun`, and `layout_size`).

### `layout check`

It reads the machines `images list` reads, adds nothing to the manual VM list, and always ends `0` with its findings: an old name is a finding, never a failure. A runner clone is a per-job copy and is not judged.

```json
{
  "convention": "<role>-<os>-<NN>",
  "follows": false,
  "conforming": [],
  "nonConforming": [
    {"name": "ci-mac", "system": "darwin", "use": "slotsRole", "suggestion": "ci-mac-01"},
    {"name": "qa-1", "system": "other", "use": "slotsRole"}
  ],
  "missing": ["dev", "ci"],
  "macOS": {"seats": 1, "limit": 2, "overLimit": false, "holders": ["ci-mac"]}
}
```

- `follows` is true only when every name follows the convention, a dev VM and a ci template exist, and the macOS count is within the limit.
- `nonConforming[].suggestion` is a conforming name for that VM. The role is `ci` for a pool template or a name that says `ci`, `runner` or `template`, `agt` for a name that says `agt` or `agent`, and `dev` for any other VM that is in use; the number is the next free one. A VM whose system Tartelet cannot read, such as a launcher VM, and an image nothing uses whose name says nothing, such as a base image, get no suggestion.
- `missing` lists `dev` when no `dev-` VM exists and `ci` when no `ci-` template exists. An `agt-` VM is never missing.
- `macOS.holders` are the macOS VMs the layout expects to run: each dev and agt VM, each ci template, and any other macOS VM that is in use as a manual VM, a role or a pool template. Linux guests are not counted. `overLimit` is true when they outnumber the limit of two. The count is by VM, not by the pool's saved runner count; `tartelet capacity` judges that.

### `layout plan --dry-run`

```json
{
  "dryRun": true,
  "nothingToDo": false,
  "renames": [
    {"from": "ci-mac", "to": "ci-mac-01", "references": "The slots plan and role list name it; tag the renamed VM as a role and update the plan."}
  ],
  "create": [{"name": "dev-mac-01", "role": "dev", "system": "mac"}],
  "macOS": {"seats": 2, "limit": 2, "overLimit": false, "holders": ["ci-mac-01", "dev-mac-01"]},
  "notes": ["No name is suggested for qa-1: its system is not known, or nothing uses it and its name says nothing about a role. Rename it by hand if it should follow the convention."]
}
```

- `renames` are steps for you to take: rename the machine with Tart, then `vm add` it again. `references` says what else names the old VM: a saved pool setting, the slots plan, or the manual VM list.
- `create` lists the dev VM or ci template the Mac would still lack after the renames, on macOS while a seat is free and on Linux after.
- `notes` flag a layout with several dev VMs or several ci templates for one system, a macOS count over the limit, and a VM left without a suggested name.
- `macOS` is the count after the plan. `nothingToDo` is true when there are no renames, no new VMs and no notes.

### Exit codes and errors

| Exit | Code | When |
|---|---|---|
| 0 | | A check or a dry-run plan, whatever it finds |
| 1 | `tartMissing`, `libraryUnavailable`, `unavailable` | Tart could not be found, a Tart library could not be listed, or a machine's size or state could not be read; the same refusals as `images list` |
| 2 | `usage` | `layout plan` was given without `--dry-run`, or an unknown flag |
| 69 | `not-running` | The app is not running |
| 70 | `storeUnreadable` | The slots file that names roles could not be read |
| 75 | `timed-out` | The app did not answer at all |

## Hints when a name is chosen

`vm add NAME`, `vm copy SOURCE --as NAME` and `slots role add NAME` still succeed for a name outside the convention. Their reply gains a `hints` array with one line that names the convention and, when the VM's system is known, a conforming name:

```json
"hints": ["`qa-1` does not follow the VM naming convention <role>-<os>-<NN> (role dev, ci or agt; os mac or lnx). A conforming name would be `dev-mac-01`. The name is kept; `tartelet help layout` has the convention."]
```

A conforming name gets no `hints` key.

## What an agent reads

`tartelet mcp serve` opens with the convention in its server instructions, so an agent that connects reads it before acting: the name pattern, the three roles, the two-macOS-guest limit, to call `layout_check` and `layout_plan` before creating, copying or renaming a VM, and to follow [Size a new Mac](#size-a-new-mac) for a new Mac.

## Size a new Mac

`tartelet layout size` proposes how to split a Mac between dev and CI so CI's queue wait stays low. It works before any job has run, from stated defaults, and again once there is history, from what the jobs measured. It writes nothing: every proposal comes with the commands that would apply it, so a person or an agent can read it first.

```sh
tartelet layout size
tartelet layout size --target-queue-p90 60 --dev-share 0.3
```

| Flag | What it does |
|---|---|
| `--target-queue-p90 S` | The 90th-percentile queue wait CI should stay under, in seconds. 120 when not given |
| `--dev-share F` | The share of the usable CPU and memory dev takes, 0.1 to 0.8. Not given, CI is sized first and dev takes what is left up to a cap |
| `--dry-run` | Accepted so every layout command reads alike. Sizing never writes, with or without it |

### What it reads

- The host: CPUs, memory, Apple's limit of two macOS guests, memory pressure, swap, and the `cpuOvercommit` setting.
- The pools: their counts, maximums and templates, and each template's size.
- The guests running now, and the machines `layout check` reads. A guest another tool runs keeps its resources; a Tart guest that is not a pool's runner counts as a dev guest.
- Job history and host samples (the ones `analytics snapshot` exports), when they exist.

### What it proposes

- **Roles:** how many guests each of `dev`, `ci` and, when an `agt-` VM exists, `agt` should be, and their vCPUs and memory.
- **Seats:** how the two macOS seats are split. With dev on macOS, a `day` preset gives dev one seat and CI one, and a `night` preset gives CI both and stops the dev VM; with dev on Linux one `ci` preset gives CI both.
- **Pools:** the CI count and size for each pool.
- **Auto-tuning limits:** floors and ceilings for `autotune.macOS.count`, `autotune.linux.count`, `autotune.vcpus` and `autotune.memoryGiB`, sized so that no single move of the tuner can break the budget.
- **Commands:** the exact `slots role add`, `slots preset save` and `settings set` commands that apply it, and in `next` the commands that validate it. A pool count that is already right needs no command.

### How it decides

1. **The budget.** CPU is the cores times `cpuOvercommit`, less the host's four-core reserve and any guest another tool runs. Memory is the lower of 70% of physical memory and physical memory less the host's 12 GiB reserve, less the same guests. Memory pressure never goes past `warning`: when pressure is already above `normal`, or swap is above 8 GiB, the Mac is over-committed, and the proposal sheds to 85% of the guest memory running now instead of growing. `host.overCommitted` and `host.reasons` say so.
2. **CI first.** CI is sized before dev, because queue wait is what people feel. The macOS pool takes both seats unless dev is on macOS; Linux takes what CPU and memory are left. When the budget is short, Linux guests shrink first, then Linux count, then macOS size, then macOS count.
3. **Dev takes the rest,** up to a cap of 35% of the budget and 8 vCPUs and 32 GiB, and never below 4 vCPUs and 16 GiB when the budget has them. With history showing the Mac idle and every queue within target, the cap rises to 50%; with a queue over target it drops to 25%.
4. **With history,** a pool with at least 20 finished jobs is sized from them: guest size from the jobs' 90th-percentile peak memory and CPU plus 25%, and count from the fewest guests whose modelled 90th-percentile queue wait is within the target, given the busiest hours' arrival rate and the mean job time. A measured queue wait over the target adds one guest when the model needs no more than the pool has; a wait under half the target lets one go. A pool with fewer jobs keeps its defaults and a note says how few there were.

### Defaults

Each default a proposal leans on is reported in `defaults` with its value and reason; these are all of them.

| Default | Value | Why |
|---|---|---|
| `memoryComfortShare` | 70% of physical memory | Guests hold at most this share, and never more than physical memory less the host reserve, so macOS keeps room for itself, its caches and your apps and memory pressure stays at normal on a quiet Mac |
| `shedShare` | 85% of the guest memory running now | Used only when memory pressure is above normal or swap is above its allowance: the proposal never grows then |
| `swapAllowance` | 8 GiB | Swap above this counts as memory pressure even when macOS reports normal; it is the allowance the capacity check already keeps for swap growth |
| `devShareCap` | 35% of the usable CPU and memory | CI is sized first and dev takes what is left up to this share: one dev VM with agents and containers is bursty, not constant |
| `devShare` | given with `--dev-share` | Dev is sized to it first and CI gets the rest |
| `devFloor` | 4 vCPUs, 16 GiB | The least a dev VM needs for a coding agent, a build and a few containers; a Mac too small for it beside any CI gets 2 vCPUs and 8 GiB |
| `guestSize.macOS` | 4 vCPUs, 8 GiB | Used when no template and no history gives a macOS runner a size |
| `guestSize.linux` | 4 vCPUs, 8 GiB | Used when no template and no history gives a Linux runner a size |
| `macOSCount` | both macOS seats | macOS jobs can run on nothing else and a Mac runs two macOS guests at most, so CI takes both whenever dev is not on macOS, and at night when it is |
| `linuxCountCap` | 4 guests | Linux guests take no macOS seat, but with no history there is no sign how many Linux jobs arrive |
| `devSystem` | Linux | A Linux dev VM takes no macOS seat, so CI keeps both; a dev VM that already exists keeps its system |
| `targetQueueP90` | 120 s | Under two minutes a push does not feel stuck; `--target-queue-p90` changes it |
| `meanJobTime` | 10 min | Used only when a pool has finished jobs but no durations |

The proposal also needs 20 finished jobs per pool before it trusts history, the same threshold auto-tuning uses. Every measured figure it used is listed in `figures`, such as `macOS queue wait p90`, `macOS peak arrivals per hour` and `host idle share`.

### The loop: size, validate, tune

1. **Size.** Run `tartelet layout size`, read `notes` and `commands`, and run the commands you agree with. Nothing has changed until you do.
2. **Validate.** After a week of jobs, compare the proposal with what happened:

   ```sh
   tartelet analytics host --since 7d
   tartelet analytics steps --since 7d
   tartelet history import
   ```

   `analytics host` shows utilization, idle time and queue depth; `analytics steps` shows whether provisioning or the job itself is the wait; `history import` brings finished jobs from GitHub into the local history.
3. **Size again.** `tartelet layout size` now answers with `basis: history` and lists the figures it used.
4. **Tune.** Ask for ranked advice, judge a changed pool mix against the host's capacity, and let auto-tuning move counts and sizes inside the limits from step 1:

   ```sh
   tartelet analytics diagnose
   tartelet allocation check
   tartelet analytics autotune run --dry-run
   ```

   Auto-tuning stays off until `tartelet analytics autotune enable`; see [Analytics](analytics.md).

`layout size` ends with the same errors as `layout check` (`tartMissing`, `libraryUnavailable`, `unavailable`, `storeUnreadable`), and a usage error (exit 2) for a `--dev-share` outside 0.1 to 0.8 or a `--target-queue-p90` of 0.
