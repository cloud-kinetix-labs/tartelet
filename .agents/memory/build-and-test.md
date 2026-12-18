# Building and testing Tartelet locally

- Package tests: `scripts/test-packages.sh` runs `swift test` in every package that has a `Tests` directory. The `Tests` workflow runs the same script. One package: `swift test --package-path Packages/VirtualMachine`.
- App build: there is no checked-in Xcode project. Run `xcodegen generate`, then
  `xcodebuild -project Tartelet.xcodeproj -scheme Tartelet -configuration Debug CODE_SIGNING_ALLOWED=NO build`.
  The generated project is gitignored.
- Lint: `swiftlint` from the repository root, as the `SwiftLint` workflow does. The app's build phase skips it with a warning when it is not installed.
  Never autocorrect `trailing_closure` (0.65.1 moves closures past comments and closing parentheses into broken layouts) or
  `redundant_type_annotation` (it strips the explicit types `Composers.admission` and `Composers.manualMachines` need).
  `swiftlint` exits 0 with no errors; the remaining warnings are non-blocking, mostly `line_length`.
  Where it is not installed (mac-alpha), fetch the pinned portable 0.65.1 zip and checksum exactly as `.github/workflows/swiftlint.yml` does.
- Settings render tests cannot press SwiftUI buttons through accessibility: an untrusted test process gets no SwiftUI
  accessibility tree (`NSHostingView` exposes one empty group). Drive the action the button calls, or key equivalents.
- `swift build` in `Packages/MenuBar` rewrites its `Package.resolved`; restore it unless a dependency change is intended.
- Host capacity live probe (read-only: sysctl, ps, lsof, `tart get`, statfs, diskutil):
  `TARTELET_LIVE_PROBE_HOME=<tart home> TARTELET_LIVE_PROBE_TEMPLATE=<vm name> swift test --filter testLiveHostSnapshot`
  in `Packages/VirtualMachine`. It prints the snapshot and the start decision and never starts or stops a guest.

## Runner pools (macOS and Linux)

- Entry points: `VirtualMachinePools` (`Packages/VirtualMachine/Sources/VirtualMachineDomain`) owns one `VirtualMachineFleet` per `RunnerPool`;
  `start(_:numberOfMachines:)`, `stop(_:)` (drain) and `stopImmediately(_:)`; `startRefusals` and each fleet's `heldStarts` explain
  why nothing started. `Composers.pools` wires both fleets to one `HostCapacityAdmission`.
- Capacity: `CapacityPolicy.evaluate(snapshot, committed:, proposed:)` is the one decision for estimates and admission.
  `HostCapacityAdmission` charges reservations from both pools. A running managed clone is charged only its remaining write
  budget: the snapshot measures what it has written as the APFS private size of its files (`RunningGuest.writtenBytes`; `du`
  overstates it by the blocks shared with the template). Unmeasured, or more than the budget, charges the full budget.
- `Tart.run` adds `--no-clipboard` when `tart run --help` lists it (Tart shares the host clipboard by default);
  keep runner guests off the clipboard when changing the run command.
- Inventory: Tart guests come from `tart run` processes, QEMU guests from QEMU's own options (`-accel`, `-machine accel=`, a
  `qemu-system-*` executable) and their `-smp`/`-m`, whatever the app is called. Other Apple Virtualization guests (Lume)
  come from the folder holding the `disk.img` their Virtualization process has open, sized from that folder's `config.json`
  (Tart and Lume both write `cpuCount`, `memorySize`, `os`); this runs only when Tart guests cannot account for every
  Virtualization process. A QEMU or Virtualization guest whose size cannot be read makes the inventory unknown, naming it.
- Every host read in `TartHostSnapshotProvider` is bounded (`readTimeout`, 20 s) and throws `HostReadTimedOut` naming the
  step: an app bundle macOS has not yet allowed onto an external volume (Extended on mac-alpha) blocks `tart` and file
  calls on its first read, behind a removable-volume prompt. File system calls run on GCD so a stuck one cannot starve the
  concurrency pool. A fresh `PRODUCT_BUNDLE_IDENTIFIER` reproduces that block in a scratch build; a FIFO `config.json`
  does not (Tart refuses it at once). The template picker's own `tart list` is not bounded and still spins in that case.
- Settings: the macOS pool reads the original `UserDefaults` keys and Keychain service; Linux uses `linux.*` keys and its own
  Keychain service. Read either pool through `settingsStore[pool:, \.field]`. There is no migration step to repeat.
  A Mac count of 0 is saved as `macOS.disabled`, never as 0 in `numberOfVirtualMachines`: the previous release reads that key
  and only offers one or two Macs, so a downgrade gets the last Mac count back.
- Fleet tests drive `FakeHost` (`VirtualMachineFleetAdmissionTests.swift`): `hold("clone"|"delete")`/`resume`, `failingClonePrefix`,
  `finish(name)`. A drain waits for every guest that was cloned, including one not yet running, so tests that drain must keep
  finishing guests until the fleet stops.

## Capacity estimate and review sheet (ticket 04)

- One decision: `CapacityPolicy.usage(...)` returns per-resource `ResourceUsage` rows (reserve, external, committed, proposed,
  available); `evaluate` derives its shortfalls from the same rows, so the estimate and admission cannot disagree.
- `HostCapacityAdmission.read(templates:)` returns a `HostCapacityReading` (snapshot, both template specs, current reservations)
  and reserves nothing. `CapacityEstimate(reading:counts:maximumCounts:)` is pure: `decision`, `usage`, `firstExhausted`,
  `linuxFit(macOSCount:)`, `usage(macOSCount:linuxCount:)`, `memory`, `storage`. Reserved guests count toward their pool's count, once.
  Storage growth per pool and `unmeasuredRunningGuests` use `CapacityPolicy.outstandingWrites(_:in:)` / `writtenBytes(_:in:)`, the
  same snapshot measurement admission charges; production reservations never carry `ManagedGuest.writtenBytes`.
- UI: `CapacityEstimateSection` (top of the Virtual Machines tab) and `CapacityReviewSheet` (tabs from `CapacityReviewTab`) in
  `Packages/Settings/Sources/SettingsUI/Internal/VirtualMachineSettings/Capacity/`. The app injects
  `readCapacity: { try await Composers.admission.read(templates: $0) }`. Accepting calls `SettingsStore.useCounts(_:)`, which only
  writes the two counts that the next start reads.
- Layout rule: at 650 × 450 the Virtual Machines tab must show the estimate, both templates and both counts at once, so both
  pools share one "Pools" section with one row each and SSH logins live in a per-pool "SSH…" popover. Keep the compact
  estimate to a headline plus one line, and name drives by what they hold ("shared drive"), never by device identifier.
  The sheet keeps its title, section picker and footer fixed; only a section's content scrolls.
- Adding a sheet tab (History, ticket 05): add a case to `CapacityReviewTab` and a branch in `CapacityReviewSheet.body`.
  Validating a recommended mix (ticket 06): build `CapacityEstimate(reading:counts:)` for the proposed counts and require
  `decision == .admit`; save with `useCounts`.
- `SettingsUI/Internal/L10n.swift` is maintained by hand (SwiftGen is not installed); add each key to `Localizable.strings` too
  and check the file with `plutil -lint`. One missing semicolon makes every Settings string fall back to English.
- Rendering without a live app: a scratch SwiftPM executable that depends on `Packages/Settings` by path can
  `@testable import SettingsUI`, host `VirtualMachineSettingsView` or `CapacityReviewSheet` in an `NSWindow` with an
  `AppStorageSettingsStore` on a throwaway `UserDefaults` suite and a fixed `readCapacity`, and save PNGs with `cacheDisplay`.
  `cacheDisplay` skips the window background, so paint `windowBackgroundColor` behind the content for dark captures.

## Manual VMs (ticket 07)

- Entry points: `ManualMachines` (`VirtualMachineDomain/ManualMachines/`) with `TartManualMachineHost` and `FileManualMachineStore`
  (`VirtualMachineData/ManualMachines/`); UI in `SettingsUI/.../VirtualMachineSettings/ManualMachines/`, below Pools.
  A machine is identified by Tart library plus name. Only references are stored (`Application Support/.../ManualMachines/machines.json`).
- Discovery adds running `tart run` guests from libraries other than the selected one; removing a discovered one records it as
  dismissed so discovery does not bring it back. External machines are only brought forward, never started or stopped.
- Linux shutdown runs a guest-side `sh -c` (`ManualMachineParsing.linuxShutdown`): `systemctl`, then the same request
  through `sudo -n`, each with `--no-ask-password --check-inhibitors=yes`, answering `tartelet-shutdown: accepted|busy|denied`.
  The Tart agent runs unprivileged, so plain `systemctl poweroff` gets "Interactive authentication required" from polkit, and
  systemd skips inhibitor locks for callers without a terminal unless `--check-inhibitors=yes` is given.
- Show Window has five outcomes (`TartManualMachineHost.WindowActivation`). A `tart run` started from a non-Aqua session
  (ssh, a launchd `System` session) has no `NSRunningApplication`, which reads as `notInThisSession`, not as a missing desktop.
  `ManualMachineProcessTests` runs guest requests in /bin/sh with PATH set to stub `systemctl`/`sudo` only.
- Never use `tart stop` for a graceful shutdown: it sends SIGINT and Tart then calls `VZVirtualMachine.stop()`, a hard power-off,
  and SIGKILLs after its timeout. Shutdown is asked of the guest through `tart exec` (needs the Tart guest agent); a refusal or
  timeout leaves the guest running.
- A manual start uses `HostCapacityAdmission.admitNow` (one check, no waiting, shares runner reservations). `start` then waits,
  bounded, for Tart to report the guest running: a detached `tart run` that exits first fails and frees its claim; one still alive
  keeps its claim until it runs or exits. Launch refuses when `tart run --help` does not list `--no-clipboard`.
- `VirtualMachinePools(protectedNames:)` refuses a pool whose clone names hold a manual VM of the runner library: pools delete
  clones by name, so a later template `base` would otherwise clone over and delete a manual `base-1`. Libraries compare by
  file identity (`ManualMachineID.isSameLibrary`), not path text. An unreadable `machines.json` is reported and never overwritten.
- Process-boundary test: `ManualMachineProcessTests` compiles a C stand-in for Tart with `/usr/bin/cc` (so `ps` shows
  `…/tart run` and no shell runs) and drives it through `TartManualMachineHost(tartPath:)`.
- Settings render tests that are `async` must wait with `Task.sleep`, not `RunLoop.main.run`: the run loop cannot drain main-actor
  tasks from inside one, so the estimate never settles and the render shows a spinner. `ResourceSample(snapshot, excluding:)` keeps
  persistent copies in the runner library out of runner history, and persistent copies are filtered from the template pickers.
- `Composers.admission` and `Composers.manualMachines` refer to each other; keep their explicit types or Swift reports a
  circular reference in the app build only (package builds pass).
- Live read-only check without touching guests: a scratch SwiftPM executable outside the repo depending on `Packages/VirtualMachine`
  by path, building `ManualMachines` with `TartManualMachineHost(launchProcess:)` that throws and `activate:` that returns false.
