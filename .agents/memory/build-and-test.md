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
