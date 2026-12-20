# Release 3 — Always-On Headless Host

A Mac can serve runner jobs with no menu bar open: an agent starts and stops Tartelet from the command line, the Mac comes back from a restart serving the same pools and the same `slots` plan, and an agent app can drive all of it as typed tools instead of shelling out.

Milestone: Release 3, issues #59, #65 and #66.

## What's new

- **Headless daemon (#59).** `tartelet daemon start` starts `Tartelet.app` with `--daemon`, with no menu-bar UI, and returns once the control socket answers. The daemon uses the same settings, Keychain credentials, pools and `slots` plan as the menu-bar app, and the same envelopes and exit codes. `daemon stop` drains every started pool, stops the daemon and releases the socket. `tartelet status` reports `answeringProcess` as `daemon` or `menuBar` ([Headless daemon mode](../daemon.md)).
- **Pools and plan restored at login (#65).** The `launchAtLogin` setting installs a login item that starts the daemon after login. A login-time start restarts the pools that were running before the restart and leaves stopped pools stopped, and keeps the saved `slots` plan and its generation in force. `tartelet status` reports `launchAtLogin`, `restoredPools`, `restoredPlan` and `restoreBlocked` ([Launching the headless daemon at login](../login-restore.md)).
- **An MCP server over the control commands (#66).** `tartelet mcp serve` speaks the Model Context Protocol on standard input and output. Each control command is one tool, generated from the same table as `tartelet schema`, and a call returns the same envelope and exit code the CLI would ([MCP server](../mcp.md)).

## Try it

```sh
tartelet daemon start
tartelet status
tartelet settings get
tartelet auth status
tartelet pool start --wait 60
tartelet slots
tartelet daemon stop
```

```sh
tartelet settings set launchAtLogin true --dry-run
tartelet settings set launchAtLogin true
tartelet settings get launchAtLogin
tartelet status
```

`status` after a login-time start shows `restoredPools` and `restoredPlan` as `true`, and `restoreBlocked` lists anything that did not fit, with its reasons.

To see the MCP server answer without a client, send it the handshake and a tool list:

```sh
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"probe","version":"0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | tartelet mcp serve
```

An MCP client is configured with the command `tartelet mcp serve`. Tool names are the command words joined by `_`, such as `vm_list` and `pool_start`.

## Safety & compatibility

**Exit codes.** The earlier tables still hold. New in this release:

| Exit | Code | When |
|---|---|---|
| 1 | `alreadyRunning` | `daemon start` while the daemon or the menu-bar app already owns the socket. The running process is left alone |
| 1 | `launchFailed` | `daemon start`: the daemon could not be started, or did not serve the socket in time |
| 1 | `missingApp` | `daemon start` was run from a `tartelet` that is not inside `Tartelet.app`, so it cannot find the app to start |
| 1 | `notDaemon` | `daemon stop` against the menu-bar app |
| 69 | `not-running` | Any command that needs the socket, after the daemon has stopped. Over MCP the same reply is structured content in the tool result |

**One owner for the socket.** The daemon and the menu-bar app never own the control socket at the same time, so they never run the same pools at once. Launching either while the other answers is refused. Of all commands, only `daemon start` starts Tartelet.

**Restore rules.**

- A restored pool or role VM still obeys the two macOS seats and the host capacity check. Anything that does not fit stays unstarted, is named in `restoreBlocked`, and a plan that no longer fits is `blocked` on `tartelet slots` with the usual reasons.
- A pool the operator stopped stays stopped: `startPoolsAtLaunch` does not override the restore. `pool stop` and `pool drain` record a pool as stopped. `daemon stop`, `SIGTERM`, `SIGINT` and quitting drain pools for shutdown but keep the saved running state, so the next login brings those pools back.
- `settings set launchAtLogin … --dry-run` shows the change and does not install or remove the login item.
- The saved running-or-stopped state, `pool-state.json`, is written readable and writable by its owner only, in its own `PoolState` folder that only the owner can open. A folder an earlier build left more open is tightened on the next save.

**MCP.** Read-only tools set `readOnlyHint`. Destructive writes (`vm stop`, `vm exec`, `vm copy-file`, `vm remove`, `vm prune`, `auth clear`, `pool stop`, `pool drain`, `slots drain`, `slots role remove`, `slots preset remove`, `hooks remove`, `hooks test`) set `destructiveHint`. Write tools take `dryRun` and `ifGeneration` where the CLI command does. `schema`, `version` and `help` are answered without an app; every other tool needs the socket. Secrets are reported only as `set` or `unset`, and `auth_set` takes `credential` plus `stdin` or `env`, never the secret. Over MCP, standard input is the transport, so pass `env` and set that variable on the `tartelet mcp serve` process.

Three commands are CLI-only and are not tools: `mcp serve` itself, `completion` (its success is a shell script, not an envelope) and `events` (a stream).

**Limits that remain.**

- Tartelet runs on macOS only. The headless daemon is the Tartelet app without its window, started from the `tartelet` that ships inside `Tartelet.app`.
- The login item is a per-user LaunchAgent, so it runs when that user logs in, not at boot. A Mac that must come back unattended after a restart needs automatic login for that user; Tartelet does not set that up.
- The daemon uses the same settings and Keychain credentials as the menu-bar app, so a Mac moved to the daemon keeps its configuration.
- The login-restore checks start `Tartelet.app` with `--daemon --login` themselves, with the stand-ins described in [Release 1](release-1.md#safety--compatibility). launchd running the login item at a real login, and a real restart of a Mac, are not part of the automated checks.
