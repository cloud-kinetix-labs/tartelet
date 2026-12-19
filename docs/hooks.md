# Host lifecycle hooks with `tartelet hooks`

An operator can have Tartelet run a saved command on the host when a documented event happens. Hooks are configured through the CLI. Each hook runs for at most 30 seconds. A failing or timed-out hook never changes pool or `slots` behaviour.

```sh
tartelet hooks list
tartelet hooks set poolStarted 'echo "$TARTELET_HOOK_EVENT $TARTELET_HOOK_POOL"'
tartelet hooks test poolStarted
tartelet hooks remove poolStarted
tartelet events --type hookRan --last 20
```

| Command | Writes | What it does |
|---|---|---|
| `hooks list` | no | Saved hooks, each with its event type, command, and last result. A read-only caller sees the event and how the last run ended; the command and output are shown as `[not shown to read-only callers]` |
| `hooks set EVENT COMMAND` | yes | Saves one command for a documented event type. An unknown type exits 2 |
| `hooks remove EVENT` | yes | Removes that hook. Removing one that is not set succeeds with exit 0 |
| `hooks test EVENT` | yes | Runs the saved command now and reports its exit code, output, duration and whether it timed out |

## Event types

| Event | When it happens |
|---|---|
| `poolStarted` | A runner pool starts |
| `poolStopped` | A runner pool stops |
| `runnerFinished` | A runner guest finishes its job and exits |
| `slotsGenerationSettled` | A `slots` generation settles |
| `slotsGenerationBlocked` | A `slots` generation becomes blocked |

One hook is saved per event type. `hooks set` replaces the command for that type.

## Time limit and failure

Tartelet runs the command with `/bin/sh -c`. After 30 seconds the process group is stopped. The hook's exit code, including a timeout, is recorded as the last result and as a `hookRan` event. Pool start, stop, drain, runner recycle and `slots` carry-out continue either way.

## Environment

The command receives event details in environment variables:

- `TARTELET_HOOK_EVENT` — the event type
- `TARTELET_HOOK_SEQ` — the event sequence number, when the run follows a live event
- `TARTELET_HOOK_TIMESTAMP` — the event timestamp
- `TARTELET_HOOK_<KEY>` — each event data field, uppercased, with non-alphanumerics turned into `_` (for example `TARTELET_HOOK_POOL`)

The hook environment is a short allow-list (`PATH`, `HOME`, `USER` and similar) plus those `TARTELET_HOOK_*` values. Secrets from the Keychain are never passed. Event data is redacted before it is placed in the environment.

## Events

Each hook run, including `hooks test`, appears in `tartelet events` as `hookRan` with `event`, `exit` and `durationMs`.

`tartelet schema` lists each `hooks` command, its result schema and its error schema.
