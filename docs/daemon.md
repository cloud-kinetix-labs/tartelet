# Headless daemon mode

A Mac with no logged-in desktop session, or an agent that should not open the menu bar, can run Tartelet as a headless daemon. The daemon serves the same control socket (`TARTELET_CONTROL_SOCKET`) and the same JSON contracts as the menu-bar app.

```sh
tartelet daemon start
tartelet status
tartelet settings get
tartelet auth status
tartelet pool start
tartelet slots
tartelet daemon stop
```

| Command | Writes | What it does |
|---|---|---|
| `daemon start` | yes | Starts `Tartelet.app` with `--daemon`, without the menu-bar UI, and waits until the control socket answers |
| `daemon stop` | yes | Drains every started runner pool, stops the daemon, and releases the control socket |

`tartelet daemon start` is answered by the command itself. Every other command still never launches the menu-bar app.

`tartelet status` reports `answeringProcess`: `daemon` or `menuBar`.

The daemon and the menu-bar app never own the control socket at the same time. Starting one while the other is answering is refused with exit `1` and code `alreadyRunning`, and the running process is left alone. `tartelet daemon stop` against the menu-bar app is refused with `notDaemon`.

`daemon stop` drains pools the same way `pool drain` does, then quits. SIGTERM and SIGINT do the same drain and release the socket, so the next `daemon start` succeeds. After the daemon has stopped, commands that need the socket exit `69`.

Settings and Keychain credentials saved through the daemon are the same ones the menu-bar app uses, and they persist across daemon restarts.

## Running without a desktop

You can run `tartelet daemon start` over SSH before anyone logs in to the desktop. The daemon serves the control socket, applies the keep-awake policy, runs the slots loop and honors `startPoolsAtLaunch`. You can read status, change settings and stop the daemon from the same session.

Tart can boot a guest with the usual pool arguments without a desktop. The host still needs enough capacity and a free macOS seat for a macOS guest. Runner registration also needs an unlocked keychain that the daemon can read without prompting. A successful `status` reply alone does not establish that access.

The menu bar, interactive VM windows and Keychain prompts need a desktop session. The optional login item runs at desktop login. It does not start the daemon at boot. Invoking the executable with `--daemon --login` runs the restore logic even without a desktop.

## Credentials and the Keychain

`tartelet auth set` never touches the Keychain itself. It hands the secret to the running app over the control socket, and the app writes it. `gitHub.privateKey` is stored as a Keychain password item, the same kind as `gitHub.appID` and the SSH logins, so it needs no keychain entitlement and works on a build signed without a provisioning profile.

For SSH logins and the app ID, `auth set` removes exactly one trailing line ending (LF, CRLF or CR) from standard input or the named environment variable. It preserves spaces and earlier line endings. A private key still needs LF line endings.

An older build kept the key as a Keychain key item. A build that can still reach that item reads it until the key is set again, and setting or clearing the key then removes it. A build without the keychain entitlement cannot see such an item at all: it stores a new password item and leaves the old one where it is.

- **Prompts:** only the code signature that wrote an item reads it without a prompt. An ad hoc signed build gets a new signature on every rebuild, so after a rebuild the first read of an item the earlier build wrote waits for one "Always Allow" on the Mac's screen, and the command exits `75` while the app waits. A build signed with a certificate keeps the same signature across rebuilds, so its reads stay silent. The first `auth set` on a Mac creates the password item from the running build, so it raises no prompt.
- **Locked login keychain:** with the keychain locked and no screen to ask for the password, as in a headless daemon, reads find nothing and writes fail at once. `auth status` then reports the credential `unset`, a pool cannot register, a write exits `70` (`storeFailed`) and keeps what was stored, and `auth clear` finds nothing to clear and reports `unset` while the item stays. `gitHub.privateKey` behaves exactly like `macOS.sshPassword` and `linux.sshPassword`. With a person logged in, the app waits on the unlock prompt instead and the command exits `75`.

`tartelet schema` describes `daemon start`, `daemon stop`, and the `answeringProcess` field on `status`.

To start the daemon at login and restore pools and the slots plan, see [Launching the headless daemon at login](login-restore.md).
