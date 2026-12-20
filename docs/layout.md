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
```

| Command | Writes | What it does |
|---|---|---|
| `help layout` | no | Prints the convention. Answered by the command itself, so it works while the app is closed |
| `layout check` | no | Reports this Mac's VM names against the convention, the roles it lacks, and its macOS seats |
| `layout plan --dry-run` | no | Lists the renames and new VMs that would reach the minimal layout. It writes nothing; there is no write mode yet, and `layout plan` without `--dry-run` is a usage error |

`tartelet schema` lists both commands with their result schema, error schema and error codes. `schema` also carries the convention itself under `layout`, and `help layout` returns it under `layout` next to the text. Both commands are MCP tools (`layout_check`, `layout_plan`, the second with `dryRun`).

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

`tartelet mcp serve` opens with the convention in its server instructions, so an agent that connects reads it before acting: the name pattern, the three roles, the two-macOS-guest limit, and to call `layout_check` and `layout_plan` before creating, copying or renaming a VM.
