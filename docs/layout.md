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
```

| Command | Writes | What it does |
|---|---|---|
| `help layout` | no | Prints the convention. Answered by the command itself, so it works while the app is closed |
| `layout check` | no | Reports this Mac's VMs against the convention: the host row, each VM's role, what to fix, the roles it lacks, and its macOS seats |
| `layout plan --dry-run` | no | Lists the rows and new VMs that would reach the minimal layout. It writes nothing; there is no write mode yet, and `layout plan` without `--dry-run` is a usage error |

Both take `--needs TRAITS` and `--project DIR`. `tartelet schema` lists them with their result schema, error schema and error codes. `schema` also carries the convention itself under `layout`, and `help layout` returns it under `layout` next to the text. Both commands are MCP tools (`layout_check`, `layout_plan`, the second with `dryRun`).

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
- `places` lists the host first, then every VM, each with `where` and a `status`: `conforming`, `row` (wants a row), `kept` (a pool template named by a saved setting), `image`, `unmanaged` or `unnamed`.
- `nonConforming[].suggestion` is the conventional name for a row that points at that machine. A launcher VM nobody declared the OS of is taken for Linux, and a machine nothing uses whose name says nothing gets none.
- `missing` lists `dev` when no VM plays that role and `ci` when no template does. `run`, `qa` and `agt` are never missing.
- `problems` lists a `run-` VM that is not protected (`fix`: `tartelet vm protect NAME on`) or holds a slot role (`tartelet slots role remove NAME`), and a pool template of the wrong system.
- `macOS.holders` are the macOS VMs the layout expects to run: each dev, agt and run VM, each ci template, a qa VM while it runs, any other macOS VM in use, and a guest in a library Tartelet does not manage while it runs. A base image or golden image holds none. Linux guests are not counted. `overLimit` is true when they outnumber the limit of two. The count is by VM, not by the pool's saved runner count; `tartelet capacity` judges that.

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
| 1 | `tartMissing`, `libraryUnavailable`, `unavailable` | Tart could not be found, a Tart library could not be listed, or a machine's size or state could not be read; the same refusals as `images list` |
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

`tartelet mcp serve` opens with the convention in its server instructions, so an agent that connects reads it before acting: the name pattern, the roles (run and qa only when needed, no stg or prd), the two-macOS-guest limit, that work runs on the host or in a VM, and to call `layout_check` and `layout_plan` before creating, copying or renaming a VM.
