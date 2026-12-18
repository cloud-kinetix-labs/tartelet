# Tartelet

macOS menu bar app that runs GitHub Actions jobs in ephemeral Tart virtual machines. The app target lives in `Tartelet/`; almost all logic is in the local Swift packages under `Packages/`.

Build, test, lint, the read-only host capacity probe and the macOS/Linux runner pool entry points: `.agents/memory/build-and-test.md`.

Job history (what is collected, retention, GitHub access, data limits, where the History pane plugs in): `.agents/memory/job-history.md`.

The `tartelet` agent command, its control socket, the signed build (`scripts/build-app.sh`) and the shared test fakes: `.agents/memory/agent-cli.md`.

## Local CI mode

PR checks are the steps of `scripts/ci/steps.yml`, run by GitHub and by this Mac alike. While iterating, run
`scripts/ci/pr --only <step,…>` (no posting). To sign off, run `scripts/ci/pr [PR]` with no `--only`: it labels the PR
`ci:local` (remote PR jobs skip), runs every step on the head merged onto its base, and posts `signoff/<step>` statuses and
one PR comment. Remove the label to bring the remote jobs back. Details, the parity check and the push trap for
workflow edits: `.agents/memory/local-ci.md`.

## Traps

- The runner tests in `Packages/VirtualMachine/Tests` execute the generated start command in a real local zsh or bash with stubbed `uname`, `curl`, `sudo`, `open` and `systemd-run`. That command ends with `sudo -n shutdown -h now`. A system `/etc/zshenv` that resets `PATH` (nix-darwin does) makes zsh use the host's real tools, so `GuestFixture` refuses to run unless every stub wins, under `-c` and under a shebang. Never weaken that check.
- Anything that must prove success over SSH prints an acknowledgement and reads it with `executeCommandReturningOutput`. Against a real guest, `CitadelSSHConnection` also throws `CommandFailed` when a command exits non-zero, so handle a thrown error as well as a missing acknowledgement. `GuestFixtureSSHConnection` never throws on exit status, so tests of that path need their own fake connection.
- `VirtualMachineFleet` replacement loops run on the main actor. Fleet tests that touch fleet state must be `@MainActor`; without that isolation the tests crashed with signal 11 about one run in eight.
