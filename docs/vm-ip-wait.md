# Guest address and readiness with `tartelet vm ip` and `tartelet vm wait`

After a manual VM, launcher VM or slots role is running, an agent can read the guest's address and wait until it is ready. Neither command starts or resumes a stopped VM.

## The commands

```sh
tartelet vm ip qa-1
tartelet vm ip qa-1 --wait 30
tartelet vm wait qa-1
tartelet vm wait qa-1 --timeout 60
tartelet vm wait qa-1 --ssh --timeout 90
```

| Command | What it does |
|---|---|
| `vm ip NAME` | Returns the running VM's IP address. A VM that is not running is refused |
| `vm ip NAME --wait S` | Waits up to S seconds for an address. `S` is 0 to 540. Exits 3 if none appears |
| `vm wait NAME [--timeout S]` | Returns once the VM reports running. `S` is 0 to 540; 120 s when not given. Exits 3 when the timeout passes first |
| `vm wait NAME --ssh` | Also waits until SSH answers, using the guest login Tartelet already has |

The VM is found by the name `vm list` shows. A launcher VM that runs a Tart machine is asked by the launcher's name. Credentials are never printed.

## Exit codes

| Exit | Code | When |
|---|---|---|
| 0 | | The address was read, or the VM is ready |
| 1 | `notRunning`, `missing`, `libraryUnavailable`, `noRoute`, `noAddress`, `missingSSHCredentials`, `tart`, `cancelled` | The VM is not running, Tart no longer lists it, its library cannot be read, it has no Tart machine to read, it has no address yet, SSH was asked for without a saved login, Tart itself could not read the guest, or the wait was cancelled |
| 2 | `usage`, `notFound`, `ambiguous` | Usage error, unknown VM, or more than one VM of that name |
| 3 | `timedOut` | `--wait` or `--timeout` ended first |
| 69 | `not-running` | The app is not running |

`tartelet schema` lists each command's flags, result schema, error schema and error codes.
