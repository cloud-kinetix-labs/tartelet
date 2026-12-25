# Recommended VM layout

A Mac stays easy to reason about when its VMs are few and named for what they do. Tartelet states one convention and builds it into the command line: `tartelet help layout` prints it, `tartelet schema` carries it as JSON, `tartelet mcp serve` hands it to a connecting agent, `tartelet layout check` compares a Mac against it, and `tartelet layout plan --dry-run` lists the steps that would reach it. A name is never refused: the convention is advice, and an old name only earns a hint.

## Names

```
<role>-<os>-<NN>
```

| Part | Values |
|---|---|
| `role` | `dev`, `ci`, `agt`, `run` or `qa` |
| `os` | `mac` (macOS) or `lnx` (Linux) |
| `NN` | two digits, such as `01` |

Examples: `dev-lnx-01`, `ci-mac-01`, `agt-lnx-01`, `run-lnx-01`, `qa-mac-02`. A ci template's per-job copies are named `<template>-<n>`, such as `ci-mac-01-1`. Tartelet makes those itself, and a copy is never judged against the convention. There is no `stg` or `prd` role.

## The minimal layout

| VM | Used for |
|---|---|
| One `dev-` VM | Interactive coding, coding agents, and local services in containers. Parallel agent branches are isolated with git worktrees or containers inside it |
| One `ci-` template | Its per-job copies (`<template>-<n>`) do build, test and proof runs. Each copy is a clean room that catches "works on my machine" bugs |
| An `agt-` VM | Only for autonomous agents that must not see the operator's SSH keys or dotfiles. Most Macs have none |

More VMs than that are usually one VM too many: a second dev VM is a second place for state to drift.

## Only when you need one

| VM | Used for |
|---|---|
| A `run-` VM | A long-lived machine you rely on staying up, such as a VM serving a service you use every day. Keep it protected (`vm protect NAME on`) and off the slot roles, so no preset can stop it or hand its seat to someone else |
| A `qa-` VM | A persistent, signed-in test guest that agents claim one at a time for hands-on and end-to-end testing. It may be rolled back to its golden image and stopped when idle. A `ci-` copy stays the throwaway per-job machine for build, tests and proofs |

Neither is a missing role: `layout check` never reports a Mac for lacking one. It does flag a `run-` VM that is not protected, or that holds a slot role, with the command that fixes it.

## Where work runs: the host, or a VM

Work runs in one of two places. A VM is a guest of one of the roles above. The **host** is the Mac itself, bare metal with no VM between the job and the hardware. Some stages cannot run in a guest, and the layout says which.

Every listing that names where work runs shows the host as its own row beside the VMs, with a `where` field that says `host` or `vm`, in the JSON and in the table: `images list`, `status`, `capacity`, `slots`, `layout check` and `layout plan`. In `images list` the host row is in `places`; `machines` stays the local machines only. Run on a terminal, those commands print a table; a pipe gets JSON. `--json` keeps the JSON on a terminal and `--text` prints the table to a pipe.

If a listed VM's details cannot be read, `images list` still exits 0. The affected row shows `unreadable` under SYSTEM, with blank CPU and memory columns. In JSON, `system` is `"unreadable"` and the row omits `cpus` and `memoryBytes`.

If a saved library outside the configured home is offline, its saved VMs appear in `staleReferences` with recovery advice. The text output shows these warnings below the table. Both conditions can occur in one listing. An unavailable configured home still fails the command.

```
$ tartelet images list --text
WHERE  NAME           SYSTEM  CPUS  MEMORY   STATE    USE       PROTECTED
host   this-mac       darwin  16    128 GiB  running  host
vm     ci-mac-01      darwin  4     8 GiB    stopped  poolTemplate
vm     run-lnx-01     other   8     16 GiB   running  manualVM  protected
```

### Which stages need the host

Say what the project needs and `layout check` and `layout plan --dry-run` report, per stage (`build`, `unit-tests`, `ci`, `e2e`, `release`), whether a VM can do it or the host must:

```sh
tartelet layout check --needs hypervisor,keychain
tartelet layout check --project ~/code/my-app
```

`--needs` takes a comma-separated list of traits. `--project` reads the traits from a folder: entitlements, `Info.plist` usage strings, framework imports and the tools a release script runs. Both can be given; `host.evidence` lists the first file that showed each trait, and `host.notes` says what could not be read (a folder that cannot be listed, a stop at 6,000 files), since a trait only that would show is then missing. A folder that cannot be listed at all is refused with `projectUnreadable`, never read as a project with no traits. A read-only caller may use `--needs` but not `--project`. A flag and a folder, rather than a committed file, because the traits are facts about the project's code that a file would only repeat, and `--needs` covers whatever the folder does not show.

| Trait | Stage on the host | Why (measured on an Apple M4 Max, macOS 27) |
|---|---|---|
| `hypervisor` | `e2e` | Hypervisor.framework answers on the host, but `hv_vm_create` fails in a macOS guest (`kern.hv_support` is 0) even with the entitlement, and a Linux guest has no `/dev/kvm`. A guest cannot run guests. Build, unit tests and CI can still run in a VM |
| `usb` | `e2e` | A guest sees only virtual USB devices, and Tart's only USB flag is `--no-usb-accessories`, so a test against an iPhone runs on the host |
| `keychain` | `release` | The host held 6 valid code-signing identities and a macOS guest held 0, so signing and notarizing run on the host. `--project` reads a declared signing team (`DEVELOPMENT_TEAM`, `notarytool`, a Developer ID) as this trait; an ad hoc build (`CODE_SIGN_IDENTITY=-` with no team) needs no keychain |
| `gpu` | `e2e` | A guest has a paravirtual GPU: a compute-bound Metal run was within 4% of the host and a bandwidth-bound one 20-35% slower, with an 8 GiB buffer cap. A speed or local-model test runs on the host |
| `system-extension` | `e2e` | A guest has its own, empty list of system extensions, and a clone forgets an approval |
| `privacy` | `e2e` | Full Disk Access and Accessibility are granted per machine: the host and a guest keep separate TCC databases, so a grant on the host does not carry over |
| `bluetooth`, `camera`, `microphone` | `e2e` | A macOS guest has a virtual Bluetooth controller that is off, no camera, and a virtual sound device |

A stage no trait names runs in a VM. When any stage runs on the host, `host.reserve` says how much CPU and memory the Mac keeps free for it, never more than half: a share for the stage itself, two guests of 4 CPUs and 8 GiB when it starts guests of its own, and room for a local model when the GPU matters.

Tartelet itself is the example: its build, unit tests and CI run in a VM (CI builds ad hoc), its end-to-end test, which starts real guests, runs on the host, and so does its release, which is signed with the team certificate held in the host's keychain.

## macOS seats

Apple lets a Mac run two macOS guests at once. One `dev-mac` plus one `ci-mac` copy fills a Mac. A `qa-mac` VM holds a seat only while it runs, since it is stopped when idle. Linux guests do not count toward the two. A layout that needs a third macOS VM to run puts the extra one on Linux, or does without it. [Splitting a Mac's macOS seats](slots.md) covers how roles and the runner pool share the two seats.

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
| `layout check` | no | Reports this Mac's VMs against the convention: the host row, each VM's role, what to fix, the roles it lacks, and its macOS seats |
| `layout size` | no | Proposes a starting split of this Mac between dev and CI, from the host, the pools and the history. See [Size a new Mac](#size-a-new-mac) |
| `layout plan --dry-run` | no | Lists the rows and new VMs that would reach the minimal layout. It writes nothing; there is no write mode yet, and `layout plan` without `--dry-run` is a usage error |

`layout check`, `layout plan` and `layout size` take `--needs TRAITS` and `--project DIR`. `tartelet schema` lists them with their result schema, error schema and error codes. `schema` also carries the convention itself under `layout`, and `help layout` returns it under `layout` next to the text. The three commands are MCP tools (`layout_check`, `layout_plan` with `dryRun`, and `layout_size`).

### How a VM gets its role

A machine keeps its own name. Other scripts and saved pool settings name a Tart machine, so the plan never renames one: a **row** takes the conventional name and points at the machine with `--guest-name`. The role comes from, in order:

1. A pool template that matches its pool's system is a `ci` template. It stays named by the saved setting, because its per-job copies carry its name.
2. What its name says: `agt` or `agent`, `qa`, `run`, `ci`, `runner` or `template`, `dev`.
3. A protected VM that holds no slot role is a `run` VM. A macOS launcher VM that holds a slot role and is not named for dev is a `qa` VM. Any other VM in use is a `dev` VM.

A row's number is the machine's own trailing number when that name is free (`desk2` becomes `dev-lnx-02`), else the next free one. These are never given a row:

- A base or golden image, which other machines are made from, and any machine whose name says so.
- A pool template of the wrong system for its pool, such as a macOS image named as the Linux pool's template. It is a finding: `layout check` reports it with `tartelet settings set linux.template NAME`.
- A guest in a Tart library other than the selected one, such as a rehearsal's scratch library. It is counted for macOS seats while it runs and for memory, and is never named, planned or sized as a role.
- A runner clone, which is a per-job copy.

A launcher VM reports `other` until its OS is stated: `tartelet vm launcher NAME --os linux` (or `--os macos`, and `vm add --launcher ... --os linux`). Until then the layout names its row as Linux and says so, in `assumedSystem`.

### `layout check`

It reads the machines `images list` reads, adds nothing to the manual VM list, and always ends `0` with its findings: an old name is a finding, never a failure.

```json
{
  "convention": "<role>-<os>-<NN>",
  "follows": false,
  "places": [
    {"where": "host", "name": "this-mac", "system": "darwin", "state": "running", "status": "host", "cpus": 16, "memoryBytes": 137438953472},
    {"where": "vm", "name": "ci-mac", "system": "darwin", "state": "stopped", "status": "row", "role": "ci", "suggestion": "ci-mac-01"},
    {"where": "vm", "name": "qa-1", "system": "other", "state": "stopped", "status": "unnamed"}
  ],
  "conforming": [],
  "nonConforming": [
    {"name": "ci-mac", "system": "darwin", "use": "slotsRole", "role": "ci", "suggestion": "ci-mac-01"},
    {"name": "qa-1", "system": "other", "use": "slotsRole"}
  ],
  "missing": ["dev"],
  "problems": [],
  "macOS": {"seats": 1, "limit": 2, "overLimit": false, "holders": ["ci-mac"]}
}
```

- `follows` is true only when every machine has or keeps a conforming name, a dev VM and a ci template exist, no run VM has a problem, and the macOS count is within the limit.
- `places` lists the host first, then every VM, each with `where` and a `status`: `conforming`, `row` (wants a row), `kept` (a pool template named by a saved setting), `image`, `unmanaged` or `unnamed`. A guest another tool runs is listed while it runs, as `unmanaged`; see [Which running virtual machines Tartelet counts](running-guests.md).
- `nonConforming[].suggestion` is the conventional name for a row that points at that machine. A launcher VM nobody declared the OS of is taken for Linux, and a machine nothing uses whose name says nothing gets none.
- `missing` lists `dev` when no VM plays that role and `ci` when no template does. `run`, `qa` and `agt` are never missing.
- `problems` lists a `run-` VM that is not protected (`fix`: `tartelet vm protect NAME on`) or holds a slot role (`tartelet slots role remove NAME`), and a pool template of the wrong system.
- `macOS.holders` are the macOS VMs the layout expects to run: each dev, agt and run VM, each ci template, a qa VM while it runs, any other macOS VM in use, a guest in a library Tartelet does not manage while it runs, and a macOS guest of another tool while it runs. When the running guests cannot all be read, `guestsUnknownReason` says why and a guest may be missing. A base image or golden image holds none. Linux guests are not counted. `overLimit` is true when they outnumber the limit of two. The count is by VM, not by the pool's saved runner count; `tartelet capacity` judges that.

### `layout plan --dry-run`

```json
{
  "dryRun": true,
  "nothingToDo": false,
  "places": ["...as layout check"],
  "rows": [
    {"machine": "ci-mac", "row": "ci-mac-01", "role": "ci", "steps": [
      "tartelet vm add ci-mac-01 --launcher --guest-name ci-mac --os macos --start <START> --stop <STOP> --status <STATUS>",
      "tartelet slots role remove ci-mac",
      "tartelet slots role add ci-mac-01"
    ], "byHand": []}
  ],
  "create": [{"name": "dev-mac-01", "role": "dev", "system": "mac"}],
  "problems": [],
  "macOS": {"seats": 2, "limit": 2, "overLimit": false, "holders": ["ci-mac-01", "dev-mac-01"]},
  "notes": ["No name is suggested for qa-1: its system is not known, or nothing uses it and its name says nothing about a role. Add a row with `--guest-name` for it (and `--os` for a launcher VM) if it should follow the convention.", "<START>, <STOP> and <STATUS> are the commands your VM tool provides to start, stop and read the status of that VM. `tartelet vm launcher NAME` shows what a launcher VM already has saved."]
}
```

- `rows` are steps for you to take: add the row that points at the machine (with its `--os`), and move its slot role to it. `<START>`, `<STOP>` and `<STATUS>` are the commands your VM tool provides to start, stop and read that VM; `tartelet vm launcher NAME` shows a launcher VM's own. `--guest-name` is the guest the VM really runs, read from the running process; when Tartelet cannot match one it writes `<GUEST NAME>` and says so in `byHand`.
- **A plan never unprotects or removes a protected VM.** For a protected machine the row is added and protected beside it, a slot role it holds moves by hand, and `byHand` says how to retire the old row once you choose to: `vm protect NAME off`, then `vm remove NAME`. `byHand` is what only a person decides.
- `create` lists the dev VM or ci template the Mac would still lack after the rows, on macOS while a seat is free and on Linux after.
- `notes` flag a layout with several dev VMs or several ci templates for one system, a macOS count over the limit, a launcher VM whose OS nobody declared, a guest in a library Tartelet does not manage, and a VM left without a suggested name.
- `macOS` is the count after the plan. `nothingToDo` is true when there are no rows, no new VMs, no problems and no notes.

### Exit codes and errors

| Exit | Code | When |
|---|---|---|
| 0 | | A check or a dry-run plan, whatever it finds |
| 1 | `tartMissing`, `libraryUnavailable`, `unavailable` | Tart could not be found, the configured home could not be listed, or a listed machine's details could not be read. Offline saved libraries produce warnings |
| 1 | `projectUnreadable` | The folder given with `--project` is not a folder Tartelet can read |
| 2 | `usage` | `layout plan` was given without `--dry-run`, `--needs` named a trait that is not one, or an unknown flag |
| 69 | `not-running` | The app is not running |
| 70 | `storeUnreadable` | The slots file that names roles could not be read |
| 75 | `timed-out` | The app did not answer at all |

## Hints when a name is chosen

`vm add NAME`, `vm copy SOURCE --as NAME` and `slots role add NAME` still succeed for a name outside the convention. Their reply gains a `hints` array with one line that names the convention and, when the VM's system is known, a conforming name that knows the role: a protected VM is a `run` VM, and a macOS slot role is a `qa` VM unless its name says dev:

```json
"hints": ["`lab1` does not follow the VM naming convention <role>-<os>-<NN> (role dev, ci, agt, run or qa; os mac or lnx). A conforming name would be `qa-mac-01`. The name is kept; `tartelet help layout` has the convention."]
```

`slots role add` on a `run-` VM warns that a slot role lets a preset stop it. A conforming name gets no `hints` key.

## What an agent reads

`tartelet mcp serve` opens with the convention in its server instructions, so an agent that connects reads it before acting: the name pattern, the roles (run and qa only when needed, no stg or prd), the two-macOS-guest limit, that work runs on the host or in a VM, and to call `layout_check` and `layout_plan` before creating, copying or renaming a VM. It also points at `layout size` and "Size a new Mac" below.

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
| `--needs TRAITS`, `--project DIR` | What the project needs from the Mac, as in [Which stages need the host](#which-stages-need-the-host). The CPU and memory the host keeps free for those stages come off the budget before any guest |
| `--dry-run` | Accepted so every layout command reads alike. Sizing never writes, with or without it |

### What it reads

- The host: CPUs, memory, Apple's limit of two macOS guests, memory pressure, swap, and the `cpuOvercommit` setting.
- The pools: their counts, maximums and templates, and each template's size.
- The guests running now, and the machines `layout check` reads. A guest another tool runs keeps its resources; a Tart guest in the selected library that is not a pool's runner counts as a dev guest, unless it is a protected VM or plays the `run` or `qa` role: that one is fixed capacity too, holds its macOS seat, and is never the dev VM. A protected VM named for dev is the dev VM and stays so: it is counted once, as fixed capacity, so no second dev VM is sized for it, it is not tagged as a role, and no preset stops it. A macOS `agt-` VM takes one of the two macOS seats; a protected one that runs is counted once among the fixed guests. A macOS dev or agent VM is proposed only while a seat is left for it: the guests outside the proposal keep theirs, a dev or agent VM that already runs keeps the one it holds, then the agent VM comes before the dev VM. One left without a seat has `count: 0` and a note, so the proposal never adds a third macOS guest. A guest or machine in a Tart library Tartelet does not manage, such as a rehearsal's scratch library, is counted for macOS seats and memory when it runs but is never named, planned or sized as a role, whatever its name.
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

5. **No VM below a floor.** When the budget cannot hold a dev VM at its floor (2 vCPUs and 8 GiB) beside one CI guest, nothing is proposed: `roles` has no dev VM, `commands` is empty, and `shortfall` says which resource is short (`memory` or `cpu`), how much is needed, available and to free, and which running guests would free enough, never a protected, `run` or `qa` VM and only one that really frees capacity. The list is names only, so a guest that another Tart library runs under the name of a protected, `run` or `qa` VM is not listed either, whether or not that VM runs: stop it by hand if it is the one you want gone. The `agt-` VM counts in the floor, and none is proposed during a shortfall. A pool with no macOS seat left, and a dev or agent VM that gets no seat, add nothing to the floor, so a Mac that proposes no VM never reports one. It names the resource that is actually short, so a memory shortage is never reported as a CPU one.
6. **The host's own stages.** With `--needs` or `--project`, the CPU and memory the stages that run on the host need (`budget.hostVCPUs` and `budget.hostMemoryGiB`, with the stages in `hostStages`) are taken off the budget first.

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

`layout size` ends with the same errors as `layout check` (`tartMissing`, `libraryUnavailable`, `unavailable`, `storeUnreadable`, `projectUnreadable`, and `readOnly` for a read-only caller that passes `--project`), and a usage error (exit 2) for a `--dev-share` outside 0.1 to 0.8 or a `--target-queue-p90` of 0.
