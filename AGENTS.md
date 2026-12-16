# Tartelet

macOS menu bar app that runs GitHub Actions jobs in ephemeral Tart virtual machines. The app target lives in `Tartelet/`; almost all logic is in the local Swift packages under `Packages/`.

## Build and test

- Package tests: `scripts/test-packages.sh` runs `swift test` in every package that has a `Tests` directory. The `Tests` workflow runs the same script.
- App: `xcodegen generate` (the `.xcodeproj` is gitignored), then `xcodebuild -project Tartelet.xcodeproj -scheme Tartelet -configuration Debug CODE_SIGNING_ALLOWED=NO build`.
- Lint: `swiftlint` from the repository root, as the `SwiftLint` workflow does. The app's build phase skips it with a warning when it is not installed.

## Traps

- The runner tests in `Packages/VirtualMachine/Tests` execute the generated start command in a real local zsh or bash with stubbed `uname`, `curl`, `sudo`, `open` and `systemd-run`. That command ends with `sudo -n shutdown -h now`. A system `/etc/zshenv` that resets `PATH` (nix-darwin does) makes zsh use the host's real tools, so `GuestFixture` refuses to run unless every stub wins, under `-c` and under a shebang. Never weaken that check.
- `SSHConnection.executeCommand` cannot see exit codes. Anything that must prove success over SSH prints an acknowledgement and reads it with `executeCommandReturningOutput`.
