# Copying files with `tartelet vm copy-file`

`tartelet vm copy-file` copies a file or folder between this Mac and a running manual VM or `slots` role VM, through Tart's guest agent. It never starts a stopped VM, and it never copies into or out of an ephemeral runner guest that belongs to a runner pool.

## The command

```sh
tartelet vm copy-file qa-1 --to-guest ./seed.json /Users/admin/seed.json
tartelet vm copy-file qa-1 --from-guest /Users/admin/result.json ./result.json
tartelet vm copy-file ci-mac --to-guest ./bundle /Users/admin/bundle --overwrite
```

Give exactly one of `--to-guest` and `--from-guest`. The other path follows the flags.

| Flag | What it does |
|---|---|
| `--to-guest HOST` | Copy the host file or folder `HOST` into the guest. The guest destination is the path after the flags |
| `--from-guest GUEST` | Copy the guest file or folder `GUEST` out to the host. The host destination is the path after the flags |
| `--overwrite` | Replace an existing destination. Without it, an existing destination is refused and left unchanged |

A relative host path is resolved against the working directory of the `tartelet` command.

## The reply

One JSON line, as every `tartelet` command answers:

```json
{"app":{"build":"293","pid":4242,"version":"0.12.0"},"exit":0,"ok":true,"result":{"bytesCopied":8,"destination":"/Users/admin/seed.json","vm":"qa-1"}}
```

- `destination` is the path that was written: the guest path for `--to-guest`, the host path for `--from-guest`.
- `bytesCopied` is the size of the copied file, or the sum of the file sizes in a copied folder.

## Which VM

The VM is found by the name `vm list` shows.

- **A Tart VM** is the machine itself, in its own library.
- **A slots role VM** is asked by the role name `slots roles` shows.
- **A launcher VM** copies through the Tart machine it runs. Name the launcher.
- **A launcher VM that runs no Tart machine** is refused with `noRoute`.
- **An ephemeral runner guest** that belongs to a runner pool is refused with `poolGuest`. Nothing is copied.
- **A stopped VM** is refused with `notRunning` and is never started.

## Exit codes

| Exit | Code | When |
|---|---|---|
| 0 | | The file or folder was copied |
| 1 | `notRunning`, `missing`, `libraryUnavailable` | The VM is stopped, suspended, starting or shutting down, Tart no longer lists it, or its library cannot be read. Nothing was copied |
| 1 | `poolGuest` | The name is an ephemeral runner guest that belongs to a runner pool. Nothing was copied |
| 1 | `noRoute` | The VM runs no Tart machine Tartelet can reach |
| 1 | `missingSource` | The source path does not exist. Nothing was copied |
| 1 | `destinationExists` | The destination already exists and `--overwrite` was not given. Nothing was changed |
| 1 | `guestAgent`, `tart`, `copyFailed` | The guest could not be reached, Tart could not run, or the copy did not finish. If the caller stops waiting, the copy's Tart and `tar` processes are ended and an unfinished destination is left as it was |
| 2 | `usage`, `notFound`, `ambiguous` | Both or neither direction flag, a missing path, an unknown VM, or more than one VM of that name |
| 69 | `not-running` | The app is not running |
| 75 | `timed-out` | The app itself did not answer in time |

`tartelet schema` lists the command's flags, result schema, error schema and error codes.
