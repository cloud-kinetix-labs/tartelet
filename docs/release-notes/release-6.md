# Release 6 — Operator Polish & Backlog

Day-to-day operation gets smaller steps: see which images a pool or role uses, move files in and out of a VM, reach a VM over SSH by name, run a host command when a pool or seat changes, keep the Mac awake while it works, let a monitor read state without being able to change it, and find out later how a long operation ended.

Milestone: Release 6, issues #67–#75.

## What's new

- **Template and image inventory (#67).** `images list` returns every local Tart machine Tartelet can see with its library, system, CPUs, memory and state, and its `use`: `poolTemplate`, `slotsRole`, `manualVM`, `runnerClone` or `unused`. It changes nothing, and does not add machines to the manual VM list. A Tart machine a launcher VM runs is reported once, as that launcher's row.
- **Files in and out of a VM (#68).** `vm copy-file NAME --to-guest HOST_PATH GUEST_PATH` and `--from-guest GUEST_PATH HOST_PATH` copy a file or folder to or from a running manual or role VM ([Copying files](../vm-copy-file.md)).
- **Host lifecycle hooks (#69).** `hooks list|set|remove|test` save one host command per event: `poolStarted`, `poolStopped`, `runnerFinished`, `slotsGenerationSettled` or `slotsGenerationBlocked`. Each run shows up in `events` as `hookRan` ([Host lifecycle hooks](../hooks.md)).
- **Keep the Mac awake (#70).** The `keepAwake` setting holds off idle sleep while a pool is started or a role VM is running, starting or stopping. `status` reports `keepAwakeHold` ([Keeping the Mac awake](../keep-awake.md)).
- **Shell completion (#71).** `completion zsh|bash|fish` prints a script generated from the same command table as `schema`, so a new command or flag appears in it without a second list.
- **Long-running operation status (#72).** `tasks` lists the operations the app is still carrying out, `tasks --all` adds the 20 most recent finished ones, and `tasks status ID` returns one. A command that ends with exit `3` reports that `id` ([Long-running operations](../tasks.md)).
- **SSH by VM name (#73).** `ssh-config` writes an SSH configuration that maps each running manual and role VM to its current address and guest user, and `--install` adds one `Include` line to `~/.ssh/config` ([SSH configuration](../ssh-config.md)).
- **Restart a role that stops on its own (#74).** `slots role restart NAME --on` starts that role again after an unexpected stop while the plan still gives it a seat. It is off by default ([Restarting a role](../slots.md#restarting-a-role-that-stops-on-its-own)).
- **Read-only access for separate callers (#75).** `control.readOnlyUsers` names local users who may read every state command and are refused every write ([Read-only control access](../control-access.md)).

## Try it

```sh
tartelet images list
tartelet tasks
tartelet tasks --all
tartelet tasks status 3f1c0a2e-6b74-4d1a-9c0e-2a7f8b91d4e0
```

```sh
tartelet vm copy-file qa-1 --to-guest ./seed.json /tmp/seed.json
tartelet vm copy-file qa-1 --from-guest /tmp/result.json ./result.json
tartelet vm copy-file ci-mac --to-guest ./bundle /tmp/bundle --overwrite
```

```sh
tartelet ssh-config --print
tartelet ssh-config --install
ssh ci-mac
tartelet ssh-config --uninstall
```

```sh
tartelet hooks set poolStarted 'echo "$TARTELET_HOOK_EVENT $TARTELET_HOOK_POOL"'
tartelet hooks test poolStarted
tartelet hooks list
tartelet events --type hookRan --last 20 --duration 0
tartelet hooks remove poolStarted
```

```sh
tartelet settings set keepAwake true --dry-run
tartelet settings set keepAwake true
tartelet status
pmset -g assertions | grep 'Tartelet keep-awake'
tartelet slots role restart qa-1 --on
```

```sh
tartelet settings set control.readOnlyUsers nobody --dry-run
tartelet settings set control.readOnlyUsers nobody
tartelet settings set control.readOnlyUsers ""
```

```sh
source <(tartelet completion bash)
tartelet completion fish | source
tartelet completion zsh > _tartelet
```

The `bash` and `fish` lines load the script into the current shell; the `zsh` script is a `#compdef` file, so save it as `_tartelet` in a directory on `$fpath`. An unknown shell exits `2`. Commands, subcommands and flags complete while the app is closed; VM, role, preset and `--host` names complete when they can be read.

`tartelet tasks status` takes the `id` a pending command reported. The `ssh-config` Host blocks are named after `vm list`, so `ssh ci-mac` works once that VM runs and has an address.

## Safety & compatibility

**Exit codes.** The earlier tables still hold. This release uses them as follows:

| Exit | Code | When |
|---|---|---|
| 0 | | A read, a copy that finished, a hook that ran, an install or uninstall that finished |
| 1 | `destinationExists` | `vm copy-file` without `--overwrite` onto an existing path. Nothing changed |
| 1 | `missingSource`, `notRunning`, `poolGuest`, `noRoute`, `guestAgent`, `tart`, `copyFailed` | `vm copy-file` could not copy. Nothing was copied, or an unfinished destination was left as it was |
| 1 | `notFound` | `hooks test` for an event with no saved hook |
| 1 | `tartMissing`, `libraryUnavailable`, `unavailable` | `images list` could not read Tart or a library |
| 2 | `usage`, `notFound`, `unknownEvent` | Both or neither of `--to-guest` and `--from-guest`, an unknown VM, task id or hook event, or `ssh-config` given more than one of `--print`, `--install` and `--uninstall` |
| 70 | `storeFailed`, `storeUnreadable` | Tartelet's SSH file, the user's SSH configuration or the tasks store could not be read or written |
| 77 | `readOnly`, `forbidden` | See below |

**Read-only versus owner access.** The user Tartelet runs as owns the control socket and may run every command. `control.readOnlyUsers` is a comma-separated list of local user names; an empty value grants nobody, and a name that is not a local user is refused.

- A granted caller may run every command `schema` marks as a read, such as `status`, `capacity`, `vm list`, `vm ip`, `events`, `audit`, `tasks`, `images list` and `settings get`. Results match the owner's, and secrets stay `set` or `unset`.
- Every write from a granted caller exits `77` with code `readOnly` and changes nothing. That includes `ssh-config`, `vm copy-file`, `vm prune`, `slots role restart`, `hooks set`, `hooks remove` and `hooks test`. The refusal is still recorded by `audit`.
- A caller with no grant is refused entirely with exit `77` and code `forbidden`.
- `hooks list` shows a granted caller each hook's event and how its last run ended, not its command or output.
- With a grant saved, Tartelet opens its Application Support folder to execute-only for other users and the socket to `0666` so those users can connect; each connection is still checked by user. Clearing the list restores the `0700` folder and `0600` socket.

**What these commands never do.**

- `images list` and `tasks` change nothing; `ssh-config --print` writes nothing.
- `vm copy-file` never starts a stopped VM, never touches an ephemeral runner guest that belongs to a pool, and refuses to overwrite unless `--overwrite` is given. If the caller stops waiting, the copy's processes are ended and an unfinished destination is left as it was.
- `ssh-config` never writes a password. A stopped, suspended, starting or missing VM, or a running one with no address yet, gets a `# NAME is stopped` style comment and no `Host` block, so SSH cannot reach a stale address. `--install` keeps `~/.ssh/config.tartelet-backup` and running it again changes nothing; `--uninstall` removes only that `Include` line.
- A hook never changes pool or `slots` behaviour: a failing or timed-out hook is recorded and everything carries on. Each hook runs with `/bin/sh -c` for at most 30 seconds, then its process group is stopped. It receives `TARTELET_HOOK_*` values and a short allow-list of variables (`PATH`, `HOME`, `USER` and similar), never Keychain secrets, and event data is redacted first. One hook is saved per event, and `hooks remove` of an unset one succeeds.
- `keepAwake` is off by default. The hold ends when every managed pool and role VM has stopped, when the setting is turned off, and when Tartelet quits. An untagged manual VM does not take it.
- A role restart happens only while the plan gives that role a seat, 60 seconds after the unexpected stop, through the same capacity check as **Start**, and never as a third macOS guest. After 3 attempts the role is left stopped and `slots` reports it `blocked` with `restartLimit`. A guest that stays up 10 minutes starts the count over. A stop from `vm stop`, a `slots` switch that takes its seat, or Settings **Shut Down** never causes a restart, and `slots drain` does not stop role VMs. Each attempt is a `slotsRoleRestart` event.

**Limits that remain.**

- `slots` still splits macOS seats only. Linux seats, a menu for presets and the external pool's side of the contract are later work, and nothing switches seats on its own except the opt-in role restart ([Splitting a Mac's macOS seats](../slots.md#not-covered-yet)).
- A launcher VM that runs no Tart machine has no way in for `vm copy-file`; it is refused with `noRoute`.
- `ssh-config` rewrites its file after later owner commands to keep addresses current; a read-only caller never rewrites it.
- `tasks --all` keeps the most recent 20 finished operations.
- Tartelet runs on macOS only.
- The automated checks use the stand-ins described in [Release 1](release-1.md#safety--compatibility); no real-guest run is recorded for `vm copy-file`, `ssh-config` or role restarts.
