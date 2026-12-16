# Building and testing Tartelet locally

- Package tests: `cd Packages/VirtualMachine && swift test`. No other package has tests yet.
- App build: there is no checked-in Xcode project. Run `xcodegen generate`, then
  `xcodebuild -project Tartelet.xcodeproj -scheme Tartelet -configuration Debug CODE_SIGNING_ALLOWED=NO build`.
  The generated project is gitignored.
- `swift build` in `Packages/MenuBar` rewrites its `Package.resolved`; restore it unless a dependency change is intended.
- `VirtualMachineFleet` replacement loops run on the main actor. Fleet tests that touch fleet state must be `@MainActor`;
  without that isolation the tests crashed with signal 11 about one run in eight.
- Host capacity live probe (read-only: sysctl, ps, lsof, `tart get`, statfs, diskutil):
  `TARTELET_LIVE_PROBE_HOME=<tart home> TARTELET_LIVE_PROBE_TEMPLATE=<vm name> swift test --filter testLiveHostSnapshot`
  in `Packages/VirtualMachine`. It prints the snapshot and the start decision and never starts or stops a guest.
