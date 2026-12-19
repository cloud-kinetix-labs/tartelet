# Splitting a Mac's macOS Seats with `tartelet slots`

Apple lets a Mac run two macOS guests at once. `tartelet slots` decides who holds those two seats: an external runner pool, persistent VMs tagged as roles, or nobody. Typical splits are "two CI runners" and "one CI runner plus a QA VM". Switching between them never cuts a running job short and never forces a VM off.

## The model

- **Seats:** two macOS seats per Mac.
- **`pool`:** an external runner pool that runs on the same Mac and follows the plan through two files (see below).
- **Roles:** manual VMs or launcher VMs from Tartelet's list, tagged with `slots role add`. A role keeps its disk across switches. Only macOS VMs that Tartelet can start and stop qualify. A launcher VM's system cannot be read, so it is declared with `--macos`. A Tart machine that a launcher VM runs, found by the launcher's guest name or else its own name, is that launcher's row and its one role, never a second VM. Another Tart machine of the same name is not listed while the launcher exists, but it is not left off silently when the claim is in doubt: if the machine runs while the launcher does not report running (stopped, or its status cannot be read), or the launcher is running, has no guest name, and the machine sits in another library than its own guest (or no single running machine of that name can be found to compare with), `vm list` names it under `hiddenByLauncher` and `slots` adds a note, each with the library, the launcher that claims the name and how to list the other machine (set the launcher's guest name). A launcher running its own guest says nothing. The launcher row has no Open: the VM's own app shows its window.
- **`off`:** a seat nobody uses.
- **Presets:** named splits saved for later.
- **The plan:** the split in force. Each write is a new generation.

Tartelet's own macOS runner pool counts against the same two seats while it is started.

## Commands

```sh
tartelet slots role add qa-1 --macos
tartelet slots preset save two-runners --pool 2
tartelet slots preset save runner-plus-qa --pool 1 --vm qa-1
tartelet slots use two-runners --wait 120
tartelet slots use runner-plus-qa --dry-run
tartelet slots switch pool qa-1 --wait 900
tartelet slots                          # the plan, what runs, and what is pending or blocked
```

| Command | Writes | What it does |
|---|---|---|
| `slots` | no | Seats, plan, what runs, steps left, blockers, guests outside the plan, the pool's report and its age |
| `slots roles` | no | Every role with its source, system and size |
| `slots role add NAME [--macos]` | yes | Tags a VM as a role. Starts and stops nothing. Refused while a plan is still being carried out if the VM runs, because that plan would stop it |
| `slots role remove NAME` | yes | Untags a role. Refused while the plan gives it a seat |
| `slots role restart NAME --on\|--off` | yes | Restarts that role after an unexpected stop, or leaves it stopped. Off by default |
| `slots set --pool N [--vm NAME]...` | yes | Sets the whole split |
| `slots switch FROM TO` | yes | Moves one seat. FROM and TO are `pool`, `off` or a role |
| `slots drain [--seats N]` | yes | Turns pool seats off; all of them without `--seats` |
| `slots use PRESET` | yes | Applies a preset |
| `slots cancel` | yes | The plan becomes what runs now. A VM already asked to shut down is left out |
| `slots preset list` / `save NAME [--pool N] [--vm NAME]...` / `remove NAME` | list no, others yes | Presets. `save` with no flags saves the current plan |

Every write takes `--dry-run`, which returns the would-be result and its steps and writes nothing. Plan writes also take `--wait S`. Every write takes `--if-generation N`: the write goes ahead only if the plan in force is still generation N, the generation the caller last read. `0` means there is no plan yet. A mismatch exits `1` with `generationConflict` and the current generation; the plan is unchanged. Without the flag, writes behave as they always have. `tartelet schema` lists each command's result schema, error schema and error codes.

### Waiting and exit codes

A write returns as soon as the plan is saved. `--wait S` then re-reads `slots` every five seconds until that generation settles. Each read is its own connection, so an interrupted wait, such as a dropped ssh session, cancels nothing: the app goes on with the plan.

| Exit | Code | When |
|---|---|---|
| 0 | | A read, an accepted write, a dry run that would be accepted, or a wait that ended settled |
| 1 | `invalidSplit`, `roleInUse`, `notMacOS`, `notManaged`, `planPending`, `seatOutsidePlan`, `noPlan`, `notInPlan`, `alreadyInPlan` | The app refused the write |
| 1 | `planChanged` | Another write saved a new plan while a `switch`, `drain` or `cancel` was prepared; nothing was changed |
| 1 | `generationConflict` | `--if-generation N` was given and the plan is no longer generation N; `error.generation` is the generation now in force |
| 1 | the first blocker's code, such as `stopRefused` | `--wait` ended while the plan was blocked |
| 1 | `replaced` | `--wait` saw a newer write replace the plan |
| 2 | `usage`, `notFound`, `ambiguous`, `reservedName`, `invalidName` | Usage error or unknown name. A negative number is a usage error, including a negative `--if-generation`. Roles are known by name, so two VMs of one name cannot both be roles |
| 3 | `stillPending` | `--wait` ended while the plan was still being carried out. `error.id` is the operation; `tartelet tasks status ID` checks it later |
| 69 | `not-running` | The app is not running |
| 70 | `planUnwritable`, `storeUnreadable` | A file in the Slots folder could not be written or read |
| 75 | `timed-out` | The app did not answer at all |

## How the app carries a plan out

The app checks the plan when a generation is saved, then every 15 seconds.

1. It stops roles that the plan leaves out, through the same request as **Shut Down** in Settings. A launcher VM's stop command can refuse, for example while a session is active; the switch then stays blocked with `stopRefused` and the stop is retried every minute. Nothing is forced.
2. It starts roles that the plan names, through the same capacity check as **Start**, and only when a seat is free. A seat is free only after the pool has applied this generation and its running and starting guests fit the plan. A job above the plan finishes first.
3. It never stops anything that is not a role: not the pool's guests, not other libraries' guests, not untagged manual VMs. A macOS guest outside the plan that holds a needed seat makes the write fail with `seatOutsidePlan`.
4. Once a generation settles, the app stops acting on it. A role started or stopped by hand afterwards stays that way until the next write, unless that role's restart setting is on and the role stopped unexpectedly while the plan still gave it a seat.

## Restarting a role that stops on its own

`tartelet slots role restart NAME --on` lets Tartelet start that role again when it stops unexpectedly, for example because the guest crashed. The setting is off until it is turned on, and `--off` turns it off. `--dry-run` shows the change and writes nothing.

A restart happens only while the current plan gives that role a seat. Tartelet waits 60 seconds after the unexpected stop, then starts the role through the same capacity check as **Start**. It never starts a third macOS guest, and it never starts when the host cannot take the guest. After 3 attempts the role is left stopped and `slots` reports it blocked with `restartLimit`. The attempts count across restarts that succeed: a guest that boots and stops again within 10 minutes of its restart keeps the attempts it used, and only a role that stayed running for 10 minutes starts over with 3. Stopping the role with `vm stop`, taking its seat away, or turning its restart setting off also starts it over.

A stop asked for by `tartelet vm stop`, by a slots switch that takes the role's seat away, or by Settings **Shut Down** never causes a restart. `slots drain` does not stop role VMs.

Each attempt is reported in `slots` (`actual.vms[].restart`, `restartAttempts`, and `blocked` when the limit is reached) and in `tartelet events` as `slotsRoleRestart`, with `name`, `attempt`, `limit` and `outcome` (`started`, `failed` or `blocked`).

What the pool's report says decides whether a start may go ahead:

- **Missing:** no pool has reported. Nothing starts (`poolNotReporting`), because a pool that never saw the plan may fill both seats.
- **Unreadable, or an unknown `schema`:** nothing starts (`poolReportUnreadable`).
- **Stale** (older than 120 seconds): if the pool had applied this generation before it went quiet, every macOS guest on the host is counted instead. If it had not, nothing starts (`poolNotReporting`), because it may still start a guest under the old cap.

## The files the external pool shares

All three live in the app's Application Support folder under `Slots/`, for example `~/Library/Application Support/<bundle id>/Slots/`. `tartelet slots` prints the folder as `directory`. Each file has exactly one writer and is replaced atomically.

`plan.json`, written by the app:

```json
{"schema": 1, "generation": 7, "externalPool": {"macOS": 1}, "vms": ["qa-1"], "updatedAt": "2027-01-15T08:00:00Z"}
```

`external-pool.json`, written by the pool:

```json
{"schema": 1, "appliedGeneration": 7, "macOS": {"running": 1, "starting": 0, "busy": 1}, "notes": ["…"], "updatedAt": "2027-01-15T08:00:05Z"}
```

`slots.json`, the roles and presets, is read only by the app.

What the pool promises when it writes `appliedGeneration: N`: every macOS start it begins from then on obeys generation N's `externalPool.macOS`, and `starting` counts any start already under way. To keep that true, read `plan.json` inside the lock that serializes starts, just before each start. Write the report at least once a minute, and never while waiting on that lock, so a long clone does not make the report stale. Lowering the cap never stops a running job. Dates are ISO 8601 in UTC; fractional seconds are accepted.

**Schema versions.** A reader refuses a schema it does not know, and the app then starts nothing. An optional field may be added without a new version. A new required field, a removed field or a field whose meaning changes raises `schema`, and the reader is updated first.

## Testing

`scripts/slots-check.sh` runs every slots test with fakes in place of Tart, VMs and the pool: the planner case by case, the Slots folder's files, and every command and refusal through the real `tartelet` command and the real app server on a temporary socket. It fails if a suite ran fewer tests than it has, since a filter that matches nothing passes. CI runs it as the `slots-check` step.

To try the commands by hand, serve the playground Mac, then point the command at it:

```sh
TARTELET_SLOTS_PLAYGROUND=/tmp/slots/control.sock swift test --package-path Packages/Control --filter SlotPlaygroundTests &
TARTELET_CONTROL_SOCKET=/tmp/slots/control.sock tartelet slots role add qa-1 --macos
touch /tmp/slots/busy     # the QA VM's stop now refuses
touch /tmp/slots/stop     # ends the playground
```

The playground's roles are `ci-mac`, `qa-1` (a launcher VM) and `linux-1`; its pool follows each plan within a second.

## Not covered yet

Linux seats, a menu for presets, and the external pool's side of the contract are later work. Nothing here switches seats on its own: every switch is a command someone runs. Restarting a role after an unexpected stop is the one automatic start, and only when that role's restart setting is on.
