# CLI binary harness

Later tickets prove new `tartelet` commands by running the shipped helper, not by calling `ControlClient` in process.

## What it runs

`scripts/cli-harness.sh` builds `Tartelet.app` when needed and runs `CLIBinaryHarnessTests`, `CLIBinaryHarnessSlotsGenerationTests`, `CLIBinaryHarnessSlotsRestartTests`, `VMCRUDHarnessTests`, `VMGuestHarnessTests`, `VMExecHarnessTests`, `VMCopyFileHarnessTests`, `SettingsCLIBinaryHarnessTests`, `CLIBinaryHarnessPoolTests`, `CLIBinaryHarnessImagesTests`, `AuthCLIBinaryHarnessTests`, `CLIBinaryHarnessKeepAwakeTests`, `CLIBinaryHarnessPruneTests`, `CLICompletionHarnessTests`, `MCPCLIBinaryHarnessTests`, `CLIBinaryHarnessOpsTests`, `CLIBinaryHarnessAnalyticsTests`, `CLIBinaryHarnessStepAnalyticsTests`, `CLIBinaryHarnessHookAnalyticsTests`, `CLIBinaryHarnessHookSafetyTests`, `CLIBinaryHarnessFleetTests`, `CLIBinaryHarnessFleetHostsTests`, `CLIBinaryHarnessDiagnoseTests`, `CLIBinaryHarnessDiagnoseEvidenceTests`, `CLIBinaryHarnessAutotuneTests`, `CLIBinaryHarnessAutotuneHoldoutTests`, `CLIBinaryHarnessAutotuneSafetyTests`, `CLIBinaryHarnessAutotuneRollbackTests`, `CLIBinaryHarnessHooksTests`, `ReadOnlyCLIBinaryHarnessTests`, `CLIBinaryHarnessDaemonTests`, `CLIBinaryHarnessLoginRestoreTests`, `SSHConfigCLIBinaryHarnessTests`, `CLIBinaryHarnessAuditTests`, `CLIBinaryHarnessTasksTests`, `CLIBinaryHarnessLayoutTests`, `CLIBinaryHarnessLayoutAgentTests`, `CLIBinaryHarnessLayoutHostTests`, `LayoutReviewTests`, and `CLIBinaryHarnessLayoutSizeTests` in `Packages/Control`. Those tests:

1. Take the helper at `TARTELET_CLI` (`Tartelet.app/Contents/Helpers/tartelet`).
2. Serve a `ControlServer` on a short `/tmp` Unix socket, with the same fakes `SlotRig` uses for Tart, VMs and the Keychain.
3. Start the helper as a subprocess with `TARTELET_CONTROL_SOCKET` set to that socket.
4. Check that stdout is exactly one JSON envelope `{ok, exit, app, result|error}`, that the process exit status equals `exit`, and that success and error replies match the schemas `tartelet schema` reports. `tartelet completion zsh|bash|fish` is an exception: success prints the completion script, and a usage error still uses the envelope. `tartelet events` is another exception: a successful stream is NDJSON, one event object per line. `tartelet mcp serve` speaks MCP on stdin and stdout and does not return the CLI envelope on success.

`tartelet schema` and `tartelet completion zsh|bash|fish` are answered by the helper itself, so they succeed with exit `0` when no app is running and when `TARTELET_CONTROL_SOCKET` is unset. Completion scripts are generated from the same command table as `schema`. Fish completion is driven with `fish --no-config` and `complete -C`; argument positions must not offer unrelated subcommand words. The harness needs `fish` on `PATH`.

`TARTELET_CONTROL_TIMEOUT` is the seconds the helper waits for the app. The harness sets it to `1` for the timeout scenario. Leave it unset in production: the default is 200 seconds.

Cloud macOS can run this harness. It needs no Tart guest.

## How a later ticket uses it

```sh
scripts/cli-harness.sh
```

To drive the helper yourself against the same kind of server:

```sh
scripts/build-app.sh "${TMPDIR:-/tmp}/tartelet-build"
TARTELET=/tmp/tartelet-build/Build/Products/Release/Tartelet.app/Contents/Helpers/tartelet

# In a test, start ControlServer on a short path, then:
TARTELET_CONTROL_SOCKET=/tmp/tt-cli.sock "$TARTELET" status
```

Add scenarios to `CLIBinaryHarnessTests`, `CLIBinaryHarnessSlotsGenerationTests`, `CLIBinaryHarnessSlotsRestartTests`, `VMCRUDHarnessTests`, `VMGuestHarnessTests`, `VMExecHarnessTests`, `VMCopyFileHarnessTests`, `SettingsCLIBinaryHarnessTests`, `CLIBinaryHarnessPoolTests`, `CLIBinaryHarnessImagesTests`, `AuthCLIBinaryHarnessTests`, `CLIBinaryHarnessKeepAwakeTests`, `CLIBinaryHarnessPruneTests`, `CLICompletionHarnessTests`, `MCPCLIBinaryHarnessTests`, `CLIBinaryHarnessOpsTests`, `CLIBinaryHarnessAnalyticsTests`, `CLIBinaryHarnessStepAnalyticsTests`, `CLIBinaryHarnessHookAnalyticsTests`, `CLIBinaryHarnessHookSafetyTests`, `CLIBinaryHarnessFleetTests`, `CLIBinaryHarnessFleetHostsTests`, `CLIBinaryHarnessDiagnoseTests`, `CLIBinaryHarnessDiagnoseEvidenceTests`, `CLIBinaryHarnessAutotuneTests`, `CLIBinaryHarnessAutotuneHoldoutTests`, `CLIBinaryHarnessAutotuneSafetyTests`, `CLIBinaryHarnessAutotuneRollbackTests`, `CLIBinaryHarnessHooksTests`, `ReadOnlyCLIBinaryHarnessTests`, `CLIBinaryHarnessDaemonTests`, `CLIBinaryHarnessLoginRestoreTests`, `SSHConfigCLIBinaryHarnessTests`, `CLIBinaryHarnessAuditTests`, `CLIBinaryHarnessTasksTests`, `CLIBinaryHarnessLayoutTests`, `CLIBinaryHarnessLayoutAgentTests`, `CLIBinaryHarnessLayoutHostTests`, `LayoutReviewTests`, `CLIBinaryHarnessLayoutSizeTests`, or a new test class that uses `CLIBinaryHarness`. Keep the socket path under `ControlSocket.maximumPathBytes` (103). Point `TARTELET_CLI` at the helper you built. If you add a test class, name it in the `--filter` of `scripts/cli-harness.sh` and raise the minimum passed count. Daemon tests start `Tartelet.app` with `--daemon` through `tartelet daemon start` and talk to that process only through the helper. Login-restore tests also start `Tartelet.app` with `--daemon --login`.

`tartelet mcp serve` is proved by driving that subprocess over stdio JSON-RPC against the same control server. It is listed in `schema` and has a usage-error reply; it does not return the CLI envelope on success, so the harness checks each tool's structured envelope against the matching command schema instead. `completion` is also CLI-only: success prints the script, not the envelope, and it is not an MCP tool. `events` is streaming and CLI-only, so it is not an MCP tool.

A new command belongs in `ControlCommands.all`. Give it a `resultSchema` and an `errorSchema` in `ControlSchemas`, list its error codes, and add a harness scenario that checks a real success reply and a real error reply against those schemas. Completion is generated from that same table, so a new command or flag appears in the scripts without a second list; `CLICompletionHarnessTests` fails when `schema` lists a command or flag that completion does not offer.

## CI

The `cli-harness` step in `scripts/ci/steps.yml` runs `scripts/cli-harness.sh`. The SignedAppBuild job runs it after the signed build check. The CI runner verifies the pinned XcodeGen and Fish archives against their SHA-256 checksums and puts their binaries first on `PATH`. The harness builds its helper in a fresh workspace and uses Fish to test the generated completions.
