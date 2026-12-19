# Launching the headless daemon at login

A Mac that restarts can come back serving jobs without anyone opening the menu bar. The `launchAtLogin` setting starts Tartelet's headless daemon at login. That login-time start restores runner pools to the state they were in before the restart, and keeps the saved `slots` plan in force.

```sh
tartelet settings get launchAtLogin
tartelet settings set launchAtLogin true
tartelet settings set launchAtLogin false --dry-run
tartelet status
tartelet slots
```

| Setting | Default | What it does |
|---|---|---|
| `launchAtLogin` | `false` | When `true`, a LaunchAgent starts `Tartelet.app` with `--daemon --login` after login. The daemon serves the control socket and does not show the menu-bar UI |

`tartelet settings get|set` reads and writes `launchAtLogin`, including `--dry-run`. A dry run shows the diff and does not install or remove the login item.

On a login-time start the daemon starts every pool that was running before the restart or shutdown, and leaves stopped pools stopped. `startPoolsAtLaunch` does not override that restore: a pool the operator had stopped stays stopped. Stopping or draining a pool records it as stopped. A daemon stop, SIGTERM, or quit drains pools for shutdown and leaves the saved running state in place, so the next login start can bring those pools back.

The saved `slots` plan and its generation survive the restart. Carry-out uses the usual pending, settled, and blocked states.

Restored pools and role VMs still obey the two macOS seats and the host capacity check. Anything that does not fit is left unstarted and reported on `tartelet status` as `restoreBlocked`, with its reasons. A plan that no longer fits is `blocked` on `tartelet slots`, with the same reasons a normal plan would name.

`tartelet status` reports:

| Field | Meaning |
|---|---|
| `launchAtLogin` | Whether the headless daemon is set to start at login |
| `restoredPools` | Whether this run restored runner pools after a login-time start |
| `restoredPlan` | Whether this run kept the saved slots plan in force after a login-time start |
| `restoreBlocked` | Pools or the slots plan that restore could not carry out, each with `target` and `reasons` |

A normal `tartelet daemon start` or menu-bar launch reports `restoredPools` and `restoredPlan` as `false`.

The daemon and the menu-bar app never own the control socket at the same time. If the menu-bar app is launched while the login daemon owns the socket, the existing refusal still applies.

`tartelet schema` describes the `launchAtLogin` setting and the restore fields on `status`.

See also [Headless daemon mode](daemon.md) and [Splitting a Mac's macOS Seats with `tartelet slots`](slots.md).
