# SSH configuration by manual and role VM name

A person or agent can reach a manual VM or a `slots` role VM over SSH by the name `vm list` shows, instead of looking up its address. `tartelet ssh-config` writes an SSH configuration file that Tartelet keeps current. Passwords are never written.

## The command

```sh
tartelet ssh-config --print
tartelet ssh-config
tartelet ssh-config --install
tartelet ssh-config --uninstall
ssh ci-mac
```

| Invocation | What it does |
|---|---|
| `ssh-config --print` | Reports the SSH configuration entries for known manual and role VMs and writes nothing |
| `ssh-config` | Writes Tartelet's own SSH configuration file and reports its path |
| `ssh-config --install` | Writes that file, adds one `Include` line to the user's SSH configuration, and keeps a backup of the previous file. Running it again changes nothing |
| `ssh-config --uninstall` | Removes that `Include` line and leaves the rest of the user's SSH configuration unchanged. If `--install` created the file, uninstall removes that leftover file |

`--print`, `--install` and `--uninstall` cannot be combined.

## What is written

Tartelet's file lives in the app's Application Support folder, `ssh_config`. Each running manual or role VM with an address becomes a `Host` block:

```
Host ci-mac
  HostName 192.168.64.21
  User admin
```

`User` is the saved guest username for that VM's system: the macOS pool login for a macOS guest, the Linux pool login for a Linux guest. The password is never written. When no guest username is saved, the `User` line is omitted.

A stopped, suspended, starting, stopping or missing VM is marked with a comment such as `# ci-mac is stopped` and has no `Host` block, so SSH cannot connect to a stale address. A running VM that has no address yet is marked the same way.

Re-running `ssh-config` updates addresses when a VM's address changes, and marks a VM that has stopped. Once the file exists, Tartelet also rewrites it after later owner commands so a changed address is kept current. A read-only caller never rewrites that file. `--print` reads the machines already on the list and writes nothing.

`--install` edits `~/.ssh/config`. The backup is `~/.ssh/config.tartelet-backup`. The `Include` line names Tartelet's file.

## The reply

One JSON line, as every `tartelet` command answers. `result.config` is the SSH configuration text. `result.path` is Tartelet's file. `--print` sets `written` to false. `--install` reports `include`, `userConfig` and `backup`.

## Exit codes

| Exit | Code | When |
|---|---|---|
| 0 | | The entries were printed, the file was written, or install or uninstall finished |
| 1 | `tart`, `cancelled` | The manual VM list could not be read, or the command stopped waiting |
| 2 | `usage` | Usage error, including combining `--print`, `--install` and `--uninstall` |
| 69 | `not-running` | The app is not running |
| 70 | `storeFailed` | Tartelet's file or the user's SSH configuration could not be read or written |

`tartelet schema` lists the command's flags, result schema, error schema and error codes.
