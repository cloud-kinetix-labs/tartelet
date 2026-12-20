# Release 1 — Agentic Control Foundation

An agent or an operator can run a Mac's runner pools, settings, credentials and VM list from a terminal, and trust every reply: one JSON line, one exit code, and the menu-bar app is never launched to answer it.

Milestone: Release 1, issues #52–#57. Every command below is read from the `tartelet` helper built from `main`; `tartelet schema` is the authority for flags, result shapes and error codes.

## What's new

- **A reply contract you can test against (#52).** Every command answers with exactly one envelope, `{ok, exit, app, result|error}`, and the process exit status equals `exit`. `tartelet schema` lists every command with its arguments, flags, result schema, error schema, error codes and the exit-code table. It works with no app running, and two runs print byte-identical JSON. The shipped helper is exercised as a subprocess by the CLI binary harness ([CLI binary harness](../cli-harness.md)).
- **Runner pool lifecycle (#53).** `pool start`, `pool stop` and `pool drain` run the same lifecycle as the menu bar, each with `--wait S`. A pool already in the requested state is left alone, so a retry succeeds ([Runner pools](../pool.md)).
- **Settings you can read and change (#54).** `settings get [KEY]` and `settings set KEY VALUE... [--dry-run]` use the checks the Settings window uses. A write is atomic, and `--dry-run` returns the before and after without saving.
- **VM list management (#55).** `vm add`, `vm copy`, `vm remove` and `vm launcher` do what the Settings window does. `vm protect NAME [on|off]` marks a manual VM, launcher VM or template so `vm remove` refuses it. `vm list` shows the mark.
- **Guarded plan writes (#56).** Every `slots` write takes `--if-generation N`. The write goes ahead only while the plan in force is still generation `N`, so two callers cannot silently overwrite each other ([Splitting a Mac's macOS seats](../slots.md)).
- **Credentials without exposing them (#57).** `auth status`, `auth set` and `auth clear` read and write the Keychain entries the Settings window uses. A value is never printed, and never taken from a command-line argument.

## Try it

```sh
tartelet schema
tartelet help pool start
tartelet status
```

```sh
tartelet settings get
tartelet settings set cpuOvercommit 2 --dry-run
tartelet settings set cpuOvercommit 2
```

```sh
tartelet auth set gitHub.privateKey --stdin < private-key.pem
tartelet auth set macOS.sshPassword --env GUEST_PASSWORD
tartelet auth status
tartelet auth clear macOS.sshPassword
```

```sh
tartelet pool start --wait 60
tartelet pool drain --wait 900
tartelet pool stop
```

```sh
tartelet vm add qa-1 --dry-run
tartelet vm add lab-vm --launcher --start 'lab-vm up' --stop 'lab-vm down' --status 'lab-vm status'
tartelet vm launcher lab-vm
tartelet vm copy base --as qa-copy --dry-run
tartelet vm protect ci-mac on
tartelet vm remove ci-mac --dry-run
```

```sh
tartelet slots use two-runners --if-generation 7 --wait 120
```

Credential names are `gitHub.appID`, `gitHub.privateKey`, `macOS.sshUsername`, `macOS.sshPassword`, `linux.sshUsername` and `linux.sshPassword`. Read the plan's generation from `tartelet slots` before a guarded write.

## Safety & compatibility

**Exit codes.** The envelope's `exit` and the process status are always the same number.

| Exit | Meaning |
|---|---|
| 0 | Success, including a repeat of a change already in effect, and a `--dry-run` that would be accepted |
| 1 | The app refused or could not do it. `error.code` names why, for example `notReady`, `capacity`, `draining`, `protected`, `roleInPlan`, `templateInUse`, `generationConflict`. A refusal changes nothing |
| 2 | Usage error: an unknown command, flag or name, a bad value, or a secret given as an argument |
| 3 | `--wait` ended while the app was still carrying the change out (`stillPending`). The app goes on with it |
| 69 | The app is not running, or is too old to have a control socket |
| 70 | Internal error, such as a settings or Keychain write that did not finish. Settings are restored |
| 75 | The app did not answer in time. The wait is 200 seconds unless `TARTELET_CONTROL_TIMEOUT` sets it |
| 77 | The control socket belongs to another user |

**Who may write.** The macOS user Tartelet runs as owns the control socket and may run every command. Another local user is refused with exit `77`. Granting a separate caller read-only access arrives in [Release 6](release-6.md).

**What these commands never do.**

- Launch the menu-bar app. Only `daemon start`, added in [Release 3](release-3.md), starts Tartelet.
- Print a secret. `settings get` and `status` report a credential as `set` or `unset`, and `auth set` refuses a value passed as an argument with exit `2`.
- Delete a machine's files. `vm remove` forgets the reference and keeps the machine on disk. `vm add` references a Tart machine without cloning it, and saves a launcher VM without starting it.
- Remove what is in use. `vm remove` refuses a protected VM, a `slots` role that holds a seat, a template a saved pool setting names, and the Tart machine a launcher VM runs.
- Change anything on a refusal or a `--dry-run`.
- Start a partial pool. `pool start` is refused as a whole when a pool with a count is missing its template, SSH login or GitHub App, when this Mac is served elsewhere, when a pool is draining, or when capacity refuses the saved counts.

`pool stop` and `pool drain` end work: `pool stop` stops every pool now and deletes the clones it created, and `pool drain` stops taking new jobs and lets running jobs finish. `settings set` is refused with `refused` while a pool or the template editor is running, except for settings documented as changeable then, such as `keepAwake`.

**Limits that remain.**

- Tartelet and Tart run on macOS, and Apple lets a Mac run two macOS guests at once, so every pool and role shares two macOS seats.
- `slots` splits macOS seats only. Linux seats, a menu for presets, and the external pool's side of the file contract are not covered yet, and nothing switches seats on its own ([Splitting a Mac's macOS seats](../slots.md#not-covered-yet)).
- A launcher VM's system cannot be read, so `slots role add` needs `--macos` for one.
- The checks behind these commands drive the real `tartelet` helper against a control server with stand-ins for Tart, VMs, the runner backend and the Keychain, on a host with no virtualization support. They boot no Tart guest and register no GitHub runner, so a run on a real Mac with real guests is still yours to do.
