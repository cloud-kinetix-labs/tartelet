# Keeping the Mac awake while runner pools run

A Mac that serves runner jobs should not idle-sleep while Tartelet is running work. The `keepAwake` setting turns that hold on or off.

```sh
tartelet settings get keepAwake
tartelet settings set keepAwake true
tartelet settings set keepAwake false --dry-run
tartelet status
```

| Setting | Default | What it does |
|---|---|---|
| `keepAwake` | `false` | When `true`, Tartelet prevents idle system sleep while any runner pool it manages is started, or any `slots` role VM is running, starting or stopping |

The hold is released when every managed pool and role VM has stopped, when `keepAwake` is turned off, and when Tartelet quits. With the setting off, Tartelet never holds the Mac awake. An untagged manual VM does not take the hold.

`tartelet status` reports `keepAwakeHold`: `true` while the hold is active. `tartelet settings get|set` reads and writes `keepAwake`, including `--dry-run`. The Settings window has the same toggle.

`tartelet schema` describes the setting on `settings get|set` and the `keepAwakeHold` field on `status`.
