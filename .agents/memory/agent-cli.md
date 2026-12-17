# The `tartelet` agent command and the control socket

`Packages/Control`. The command forwards argv to the running app over a per-user unix socket; the app runs each
command through the objects the Settings window and the menu bar use and answers in JSON. Reads only so far
(`status`, `capacity [--macos N] [--linux N]`, `vm list`, `history`); writes are planned in
`t3-chief/docs/plans/2026-12-17-tartelet-cli.md` (PR 2b).

## Layout

- `ControlProtocol`: the request line, the reply envelope (`ok`, `exit`, `app`, `result` | `error`), exit codes,
  the socket path and `ControlCommands`, the one table behind help, schema and parsing. Compiled into both ends.
- `ControlClient` + `TarteletCLI/main.swift` (Xcode `type: tool` target, product `tartelet`): answers `help`,
  `--help`, `schema` and `version` itself, so they work with the app closed; forwards everything else unparsed.
- `ControlData.ControlServer`: POSIX socket, `getpeereid` uid check, one line in within 5 s, one line out.
- `ControlDomain.ControlService` (`@MainActor`) and its JSON projections. `Composers.controlServer` starts first
  in `applicationDidFinishLaunching` and stops in `applicationWillTerminate`.
- Adding a command: a row in `ControlCommands.all`, a case in `ControlService.handle`, a projection.

## Rules that are easy to break

- Socket: `~/Library/Application Support/<bundle id>/control.sock`, 0600, folder 0700. At launch a socket that
  answers is left alone (another copy runs); one that refuses is stale and replaced. Quit unlinks it only if it is
  still the inode this copy bound. `TARTELET_CONTROL_SOCKET` overrides the client's path.
- The command finds its app through its own path (symlinks resolved) and reads that bundle's id, so a copy built
  with another `PRODUCT_BUNDLE_IDENTIFIER` gets its own defaults, Application Support, history and socket, and its
  embedded command talks to it. Use that for live proofs beside a Tartelet someone is using.
- Only `vm list` may write: it calls `ManualMachines.refresh()`, which saves newly discovered guests, as the open
  Settings window does every 5 s. `ControlServiceTests` fails if any other read saves the manual list, settings or
  history, runs `tart` against a library, or calls GitHub.
- `status` builds `ConfigurationState`, which reads the Keychain on the main actor; a prompt behind a locked screen
  stalls the app, and the client then exits 75 naming the Keychain. Secrets appear only as `set` / `unset`.
- Exit codes: 0 ok, 1 refused, 2 usage, 69 not running, 70 internal, 75 timed out (200 s), 77 another user.
- Socket tests must run the client off the main thread (`Task.detached`): the handler is main-actor, and a
  synchronous client on the main thread deadlocks until its timeout.
- A refused connection is answered and closed before the request is read, so the client reads the reply even
  when its write failed.
- A request has no time limit inside the app. One stuck on a macOS prompt keeps its connection and its `tart`
  process after the client gives up at 200 s, so an agent retry loop piles them up: never retry a 75 automatically.
- The socket opens after `jobHistory.load()`, so `history` never answers from an empty, unloaded ledger.

## Build and signing

- `scripts/build-app.sh [derived-data] [xcodebuild settings…]`: ad hoc signed Release with the app's entitlements
  dropped (no identity can supply the team prefix of `keychain-access-groups`) and `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`,
  then `codesign --verify --deep --strict` of the app and of `Contents/Helpers/tartelet`. CI job `SignedAppBuild`
  in `tests.yml` runs it. It also turns coverage off (`CLANG_ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO`):
  the scheme's test plan otherwise instruments a plain `xcodebuild build`, Release included, and an instrumented
  `tartelet` writes `default.profraw` into the agent's working directory. Earlier preview builds are instrumented.
  `-enableCodeCoverage NO` is rejected outside `test`.
- The command lives in `Contents/Helpers`, never `Contents/MacOS`, where `tartelet` and `Tartelet` are one file on a
  case-insensitive volume. XcodeGen 2.49.1 embeds and signs it from a target dependency with
  `copy: {destination: wrapper, subpath: Contents/Helpers}`. The tool target clears `CODE_SIGN_ENTITLEMENTS`.
- Shared test fakes for `ManualMachines` (`FakeManualHost`, `FakeManualStore`, `FakeManualAdmission`) are the
  `VirtualMachineTestSupport` product of `Packages/VirtualMachine`; use them instead of another copy.
