# Release 2 — Day-2 Ops & Guest Execution

Once a pool is running, an agent or an operator can follow what happens, see who changed what, collect a diagnostic bundle, reach into a manual or role VM, and clear leftover runner clones, all through the same one-line JSON replies as [Release 1](release-1.md).

Milestone: Release 2, issues #58 and #61–#64.

## What's new

- **An event stream with replay (#58).** `tartelet events` streams lifecycle and state changes as NDJSON, one object per line, each with a `seq`, a `type`, a `timestamp` and `data`. `--since SEQ` and `--last N` replay what was kept before streaming on, so a caller that connects late still sees what happened. `--type`, `--count` and `--duration S` bound the stream.
- **Logs and a diagnostic bundle (#58).** `logs export` writes redacted logs to a file or into the reply. `logs export --bundle` writes one zip with the logs, snapshots of `status`, `slots`, `capacity` and `vm list`, the local `history` report, recent events and a manifest.
- **Job history import and allocation review (#58).** `history import` brings job history in from GitHub. `allocation check` returns the allocation review as JSON, and `allocation apply` saves it, with `--dry-run` to preview.
- **Guest address and readiness (#61).** `vm ip NAME` returns a running VM's address and `vm wait NAME` returns once it reports running, with `--ssh` once SSH answers ([Guest address and readiness](../vm-ip-wait.md)).
- **Orphaned clone cleanup (#62).** `vm prune` lists, and with no `--dry-run` deletes, ephemeral runner clones that Tartelet created and no longer owns, for example after a crash.
- **Commands inside VMs (#63).** `vm exec NAME -- COMMAND...` runs a command in a running manual or `slots` role VM and returns its exit code, standard output and standard error. `--host NAME` reaches the VMs of another Mac ([Running a command in a VM](../vm-exec.md)).
- **An audit log of writes (#64).** `audit` returns every control-socket write, refused ones included: when, which command, its non-secret arguments, who called, how it ended, and a `slots` write's plan generation before and after. Each entry also appears in `events` as an `audit` event.

## Try it

```sh
tartelet events --last 20 --duration 0
tartelet events --since 120 --type poolStarted --type poolStopped
tartelet events --count 5
```

```sh
tartelet logs export --output /tmp/tartelet.log
tartelet logs export --bundle --output /tmp/tartelet-diagnostics.zip
tartelet history import --wait 120
tartelet allocation check
tartelet allocation apply --dry-run
```

```sh
tartelet vm ip qa-1 --wait 30
tartelet vm wait qa-1 --ssh --timeout 90
tartelet vm exec qa-1 -- /usr/bin/uptime
tartelet vm exec ci-2 --timeout 300 -- sh -c 'cd work && make test'
tartelet vm exec qa-1 --host studio -- /usr/bin/uptime
```

```sh
tartelet vm prune --dry-run
tartelet vm prune
tartelet audit --last 20
tartelet audit --since 2026-12-19T00:00:00Z
```

`--host studio` names a Mac in `~/.config/tartelet/hosts.json`, a local file that is not part of this repository; its format is in [Running a command in a VM](../vm-exec.md#which-vm-and-which-mac). The reply to `vm exec` has `ok: true` and `exit: 0` whenever the guest command ran; the guest's own exit code is `result.exitCode`.

## Safety & compatibility

**Exit codes.** The Release 1 table still holds. This release adds:

| Exit | Where | When |
|---|---|---|
| 3 | `vm ip --wait`, `vm wait`, `history import --wait` | The wait ended first (`timedOut`, `stillPending`) |
| 75 | `vm exec` | The command outlasted `--timeout` (`timedOut`), or its input did not arrive within a minute (`stdinTimeout`). The command may still be running in the VM, so look before running it again |
| 255 | `vm exec --host` | ssh could not run the command on that Mac (`unreachableHost`) |
| 1 | `vm exec`, `vm ip`, `vm wait` | The VM is not running (`notRunning`), is not listed by Tart (`missing`), or has no Tart machine to reach (`noRoute`). Nothing was run. `vm exec` also refuses an ephemeral runner guest that belongs to a pool (`poolGuest`) |
| 1 | `history import`, `logs export` | GitHub refused the credentials (`unauthorized`) or could not be reached (`unreachable`); the output path could not be written (`unwritable`) |
| 2 | `events`, `audit` | A negative or non-numeric `--last` or count, a `--since` that is not a sequence number (`events`) or an ISO 8601 time (`audit`), or `events` given both `--since` and `--last` |

`events` is the one command whose success is not the envelope: it prints NDJSON and exits `0` when the stream ends or the client disconnects. A failure before the stream starts is the usual envelope.

**Read-only versus owner access.** `events`, `logs export`, `allocation check`, `audit`, `vm ip` and `vm wait` are reads. `history import`, `allocation apply`, `vm prune` and `vm exec` are writes, so a caller with read-only access (see [Release 6](release-6.md)) is refused them with exit `77`. Every write, refused or not, is recorded by `audit`; a read is not.

**What it never changes.**

- `vm exec`, `vm ip` and `vm wait` never start or resume a stopped VM, and `vm exec` never runs in an ephemeral runner guest that belongs to a pool.
- `vm prune` deletes only ephemeral clones named `<template>-<n>` for a saved pool template that no running or starting runner owns. It never lists or deletes templates, manual VMs, role VMs, launcher VMs, persistent copies or protected VMs. Tartelet knows its clones by that name alone, so keep a machine you made by hand under such a name with `vm protect`. `--dry-run` deletes nothing.
- `history import` only reads GitHub, and running it again updates the same jobs instead of adding copies. `allocation apply` saves the pool counts and starts or stops nothing.
- Nothing leaves the Mac: `logs export` sends nothing anywhere, and secrets are redacted from exported logs, bundles and events. A bundle path that cannot be written exits `1` and leaves no partial archive.
- `audit` never records a secret. For `vm exec` an entry keeps the VM, the flags and the program name, and the rest of the command line is `[not recorded]`.

**Limits and retention.**

- `events` and `audit` each keep the most recent 1000 entries across app restarts. A `--since` older than that begins with an `eventsTruncated` line naming the oldest `seq` kept. A `seq` is never reused after a restart.
- `vm exec` runs no shell: give full paths, or `-- sh -c '…'`. Standard input is passed on only from a pipe or a file, up to 1 MiB. Each output keeps its first 1 MiB and says when it was cut. `--timeout` is 1 to 540 seconds, 120 by default. `--user` runs the command through `sudo -n`, which never prompts.
- `vm ip --wait` and `vm wait --timeout` take 0 to 540 seconds; `vm wait` waits 120 by default.
- A launcher VM that runs no Tart machine, such as one another tool virtualizes, has no way in: `vm exec`, `vm ip` and `vm wait` refuse it with `noRoute`. Use that VM's own access.
- `--host` needs the other Mac to run Tartelet and the same version of the command, with a key that logs in over ssh without a password or passphrase. Of this release's commands, only `vm exec` takes `--host`.
- Tartelet runs on macOS only.
- The automated checks use the stand-ins described in [Release 1](release-1.md#safety--compatibility). `vm exec` was also run by hand on two Macs, including a command in a launcher VM's Tart guest over `--host`; no real-guest run is recorded for the other commands.
