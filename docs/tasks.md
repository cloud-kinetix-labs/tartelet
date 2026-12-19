# Long-running operations with `tartelet tasks`

Some commands leave the app carrying a change out after the command returns: a `slots` plan being applied, a pool draining, or a history import. `tartelet tasks` lists those operations. A command that ends pending (exit `3`) reports the operation `id`, so a wait that ended early can be checked later instead of retried.

```sh
tartelet slots use runner-plus-qa --wait 120
tartelet tasks
tartelet tasks --all
tartelet tasks status 3f1c0a2e-6b74-4d1a-9c0e-2a7f8b91d4e0
```

| Command | Writes | What it does |
|---|---|---|
| `tasks` | no | Running operations: `id`, `kind`, `state`, `startedAt` |
| `tasks --all` | no | Running operations, plus the most recent finished ones, up to 20, with `outcome` |
| `tasks status ID` | no | One operation. An unknown id exits `2` with `notFound` |

Listing operations changes nothing. A caller named in `control.readOnlyUsers` may list operations and read `tasks status`. `kind` is the command that started the work, such as `slots`, `pool drain`, or `history import`. `state` is `running` or `finished`. A finished operation's `outcome` is `succeeded`, `failed`, or `replaced`.

`slots` writes, `pool start|stop|drain`, and `history import` create an operation when the app is still carrying the change out. `--wait S` on those commands ends `3` (`stillPending`) with that `id` when S seconds pass first. `history import --wait S` is the import's wait; without `--wait`, import stays until it finishes.

`tartelet schema` lists each command's flags, result schema, error schema and error codes.
