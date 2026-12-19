# Running a Command in a VM with `tartelet vm exec`

`tartelet vm exec` runs a command inside a running manual VM or `slots` role VM, through Tart's guest agent. There is no screen to open and no address to know: the VM is named, and Tartelet finds the Tart machine and its library. It never starts a stopped VM, and it never runs in an ephemeral runner guest that belongs to a runner pool. From one Mac, `--host` reaches the VMs of another.

## The command

```sh
tartelet vm exec qa-1 -- /usr/bin/uptime
tartelet vm exec ci-2 -- sh -c 'cd work && make test'
tartelet vm exec qa-1 --timeout 500 -- /opt/tools/self-test.sh --load
tartelet vm exec qa-1 --user admin -- id -un
tartelet vm exec qa-1 --host studio -- /usr/bin/uptime
printf '%s\n' "$(cat token.txt)" | tartelet vm exec qa-1 -- /opt/tools/import-token
```

The command is what follows `--`, exactly as written. It runs in no shell, so give the program's full path unless it is in the guest's system folders, and quote nothing for a shell that is not there. For a shell, piping or redirection, run one: `-- sh -c '…'`. A `--help` or a flag after `--` belongs to the command.

| Flag | What it does |
|---|---|
| `--timeout S` | How many seconds the command may run: 1 to 540, 120 when not given |
| `--user USER` | Runs as this user in the guest, through `sudo -n`, which never prompts for a password |
| `--host NAME` | Runs the command on the Mac named NAME in the hosts file, over ssh |

## The reply

One JSON line, as every `tartelet` command answers. When the guest command ran, the envelope `exit` is `0` and `ok` is true, whatever the guest exited with. The guest's own exit code is `result.exitCode`:

```json
{"app":{"build":"293","pid":4242,"version":"0.12.0"},"exit":0,"ok":true,"result":{"exitCode":7,"stderr":"not found\n","stderrTruncated":false,"stdout":"","stdoutTruncated":false,"vm":"qa-1"}}
```

- `exitCode` is the command's, as the guest reports it.
- `stdout` and `stderr` are separate, read as UTF-8 text, and each keeps its first 1 MiB; `stdoutTruncated` or `stderrTruncated` says when more was written and dropped. Write large output to a file in the guest instead.
- The command's standard input is passed through when it is a pipe or a file, up to 1 MiB. Anything else is left alone: a terminal would wait for Ctrl-D, and an agent's shell may hand down a socket or a pipe that never ends, which would wait for good. To be sure nothing is read, add `</dev/null`. The input travels on the connection to the app and then into the guest: it is in no argument, no file and no log.

## Which VM, and which Mac

The VM is found by the name `vm list` shows, in the selected Tart library or in any other one Tartelet knows.

- **A Tart VM** is the machine itself, in its own library.
- **A slots role VM** is asked by the role name `slots roles` shows, the same name `vm list` shows.
- **A launcher VM** runs its command in the Tart machine it runs, named by the launcher's guest name or else by the launcher's own name. That machine is the launcher's row, so name the launcher: `vm exec` on the machine's own name says so.
- **A launcher VM that runs no Tart machine**, such as one another tool virtualizes, has no way in. It is refused by name: use that VM's own access, such as ssh.
- **An ephemeral runner guest** that belongs to a runner pool is refused with `poolGuest`. Nothing runs.
- **A stopped VM** is refused with `notRunning` and is never started.
- **`--host NAME`** asks another Mac. The names live in a local file, `~/.config/tartelet/hosts.json`, which is not part of this repository:

```json
{
  "hosts": {
    "studio": {"ssh": "admin@studio"},
    "lab": {"ssh": "lab-mac", "tartelet": "/opt/homebrew/bin/tartelet"}
  }
}
```

`ssh` is the destination as the `ssh` command takes it. `tartelet` is how the command runs on that Mac; leave it out when `tartelet` is on the path ssh finds there. That Mac needs the app and its own `tartelet`, a key that logs in without a password or a passphrase (nothing here can answer a prompt), and the same version of this command.

## Exit codes

Only a command that did not run is an error. Check `ok` in the reply to tell a failing guest command from a failing `vm exec`: a guest command that ran leaves `ok` true and envelope `exit` 0, and puts the guest's exit in `result.exitCode`.

| Exit | Code | When |
|---|---|---|
| 0 | | The guest command ran. Its own exit code is `result.exitCode` |
| 1 | `notRunning`, `missing`, `libraryUnavailable` | The VM is stopped, suspended, starting or shutting down, Tart no longer lists it, or its library cannot be read. Nothing was run |
| 1 | `poolGuest` | The name is an ephemeral runner guest that belongs to a runner pool. Nothing was run |
| 1 | `noRoute` | The VM runs no Tart machine Tartelet can reach |
| 1 | `guestAgent` | The VM runs, but its Tart guest agent did not answer or could not start the command, which did not run. A program not on the guest agent's PATH is the usual cause: give its full path |
| 1 | `tart` | Tart itself could not run the command, so the guest was not reached |
| 1 | `stdinTooLarge` | The standard input is over 1 MiB and was not passed on |
| 2 | `usage`, `notFound`, `ambiguous`, `unknownHost`, `hostsFile` | Usage error, unknown VM or host, or a hosts file that cannot be read |
| 75 | `timedOut` | The command outlasted `--timeout`. Tartelet stopped waiting; the command may still be running in the VM, so look there before running it again |
| 75 | `stdinTimeout` | Input on the way to the app did not end within a minute. The command reads its whole input first, so this is a slow connection's doing |
| 75 | `timed-out` | The app itself did not answer in time |
| 69 | `not-running` | The app is not running |
| 255 | `unreachableHost` | `--host`: ssh could not run the command on that Mac. The message is ssh's own |

## What to know

- The command reads its whole standard input before it asks the app, and waits for its end as any reader does: `tail -f log | tartelet vm exec …` waits until Ctrl-C.
- The command runs as the user the guest's Tart agent runs as, with that agent's environment, not in a login shell.
- A command that leaves a background process holding its output open is waited for until that process exits, because the output is not at its end before. Redirect the output of anything started in the background: `-- sh -c 'server >/tmp/log 2>&1 &'`.
- After a timeout the command may still run in the guest. Tartelet ends only its own wait.
- `tartelet schema` lists the command's result schema, error schema and error codes.
