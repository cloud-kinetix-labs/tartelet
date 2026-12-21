# Read-only control access

The user Tartelet runs as owns the control socket and may run every command. `control.readOnlyUsers` grants named local users read-only access, so a monitoring process running as another user can read state and cannot change it.

## Setting

```sh
tartelet settings get control.readOnlyUsers
tartelet settings set control.readOnlyUsers nobody --dry-run
tartelet settings set control.readOnlyUsers nobody
tartelet settings set control.readOnlyUsers ""
```

The value is a comma-separated list of local user names. An empty value grants nobody. `--dry-run` validates and shows the diff without saving. A name that is not a local user is refused.

## What a granted caller may do

A granted read-only caller may run every command `schema` marks as a read, including `status`, `capacity`, `vm list`, `vm ip`, `vm wait`, `images list`, `history`, `events`, `logs export`, `allocation check`, `analytics job`, `analytics host`, `analytics steps`, `analytics tests`, `analytics cache`, `analytics selective`, `analytics snapshot`, `analytics diagnose`, `analytics autotune status`, `audit`, `tasks`, `hooks list`, `layout check`, `layout plan --dry-run` (with `--needs`, never `--project`, which reads a folder as the app's owner and is refused for a read-only caller), `slots` reads, `settings get`, and `auth status`. The results match the owner's, and secrets stay reported only as set or unset, except that `hooks list` shows a hook's event and last exit but not its command or output. Writes, including `ssh-config`, `vm prune`, `slots role restart`, `hooks set`, `hooks remove`, `hooks test`, `analytics report`, `analytics fleet`, `analytics autotune enable|disable|run`, and `vm copy-file`, are refused.

Every write is refused with exit `77` and error code `readOnly`. Nothing changes. The refused write is still recorded in the audit log.

A caller with no grant is refused entirely, as when the socket belongs to another user: exit `77`, code `forbidden`.

The granted user must be able to reach the socket path. With a grant saved, Tartelet opens its Application Support folder to execute-only for others and the socket to `0666` so those users can connect; each connection is still checked by uid. Clearing the list restores the owner-only `0700` folder and `0600` socket.
