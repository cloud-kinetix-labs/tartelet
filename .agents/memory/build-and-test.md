# Building and testing Tartelet locally

- Package tests: `scripts/test-packages.sh` runs `swift test` in every package that has a `Tests` directory. The `Tests` workflow runs the same script. One package: `swift test --package-path Packages/VirtualMachine`.
- App build: there is no checked-in Xcode project. Run `xcodegen generate`, then
  `xcodebuild -project Tartelet.xcodeproj -scheme Tartelet -configuration Debug CODE_SIGNING_ALLOWED=NO build`.
  The generated project is gitignored.
- Lint: `swiftlint` from the repository root, as the `SwiftLint` workflow does. The app's build phase skips it with a warning when it is not installed.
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
- Inventory: Tart guests come from `tart run` processes, QEMU guests from QEMU's own options (`-accel`, `-machine accel=`, a
  `qemu-system-*` executable) and their `-smp`/`-m`, whatever the app is called. A QEMU guest that cannot be read with
  confidence, or a Virtualization.framework process no Tart guest accounts for, makes the inventory unknown and holds starts.
- Settings: the macOS pool reads the original `UserDefaults` keys and Keychain service; Linux uses `linux.*` keys and its own
  Keychain service. Read either pool through `settingsStore[pool:, \.field]`. There is no migration step to repeat.
  A Mac count of 0 is saved as `macOS.disabled`, never as 0 in `numberOfVirtualMachines`: the previous release reads that key
  and only offers one or two Macs, so a downgrade gets the last Mac count back.
- Fleet tests drive `FakeHost` (`VirtualMachineFleetAdmissionTests.swift`): `hold("clone"|"delete")`/`resume`, `failingClonePrefix`,
  `finish(name)`. A drain waits for every guest that was cloned, including one not yet running, so tests that drain must keep
  finishing guests until the fleet stops.
