# Starting, stopping and draining runner pools with `tartelet pool`

`tartelet pool start`, `pool stop` and `pool drain` run the same pool lifecycle as the menu bar, over the control socket. They never launch the menu-bar app. The headless daemon answers them the same way; see [Headless daemon mode](daemon.md).

```sh
tartelet pool start
tartelet pool start --wait 60
tartelet pool drain --wait 900
tartelet pool stop
tartelet status
```

| Command | Writes | What it does |
|---|---|---|
| `pool start [--wait S]` | yes | Starts every pool whose saved count is above 0, after the menu bar's readiness check |
| `pool stop [--wait S]` | yes | Stops every pool now and deletes the clones it created |
| `pool drain [--wait S]` | yes | Stops taking new jobs; running jobs finish. The menu bar's Stop is this drain |

A pool already in the requested state is left as it is, so a retry succeeds. `tartelet status` reports each pool's `started` and `stopping` flags after every command.

Start is refused, and nothing is started, when a pool with a count is missing a template, SSH login or GitHub App, when this Mac is served elsewhere, when a pool is draining, or when capacity refuses the saved counts. The error names the reasons.

`--wait S` stays until start has started, or until stop or drain has stopped. If S seconds pass first, the command exits `3` (`stillPending`) with the operation `id`, and the app goes on with the change. `tartelet tasks` lists running operations.

`tartelet schema` lists each command's flags, result schema, error schema and error codes.

When `keepAwake` is on, Tartelet keeps the Mac from idle sleep while a pool is started. See [Keeping the Mac awake while runner pools run](keep-awake.md).
