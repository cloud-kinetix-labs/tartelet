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

`tartelet schema` describes `daemon start`, `daemon stop`, and the `answeringProcess` field on `status`.

To start the daemon at login and restore pools and the slots plan, see [Launching the headless daemon at login](login-restore.md).
