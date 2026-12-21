# MCP server

`tartelet mcp serve` starts a Model Context Protocol server on standard input and output. An agent talks to Tartelet as typed tools instead of shelling out.

## What it serves

Tools are generated from the same command table as `tartelet schema`. Each tool name is the command words joined by `_` (`vm list` is `vm_list`). The input schema lists that command's arguments and flags. Write tools take `dryRun` and `ifGeneration` when the CLI command does.

A tool call runs the matching command: `schema`, `version`, and `help` are answered locally; every other tool goes over the control socket. The tool result is the same JSON envelope the CLI would print, including `exit`. When the app is not running, a socket-backed tool returns exit `69` and `not-running` as structured content.

`mcp serve` itself is CLI-only: `schema` lists it, and it is not a tool. `completion` is also CLI-only: success prints a shell script, not the CLI envelope, and it is not a tool. `events` is streaming: `schema` marks it `streaming` and `cliOnly`, and it stays off the tool list. `logs export`, `history import`, `allocation check`, `allocation apply`, `analytics job`, `analytics host`, `analytics steps`, `analytics tests`, `analytics report`, `analytics cache`, `analytics selective`, `analytics snapshot`, `analytics fleet`, `analytics diagnose`, `analytics autotune status`, `analytics autotune enable`, `analytics autotune disable`, `analytics autotune run`, `audit`, `tasks`, `tasks status`, `ssh-config`, `vm prune`, `vm copy-file`, `slots role restart`, `layout check`, `layout plan`, `hooks list`, `hooks set`, `hooks remove`, and `hooks test` are tools, with the same flags and result schemas as the CLI. `analytics_report` takes the JSON report as `report`, because MCP stdin is the transport.

## Server instructions

The server's instructions are what a client reads on connecting. Besides saying that each tool is one control command, they carry the VM layout convention in a few lines: name VMs `<role>-<os>-<NN>`, keep one `dev-` VM, one `ci-` template and an `agt-` VM only when an agent must not see the operator's keys, add a `run-` or `qa-` VM only when you need one, remember that a Mac runs two macOS guests at most, and call `layout_check` and `layout_plan` before creating, copying or renaming a VM. A name is never refused; `vm_add`, `vm_copy` and `slots_role_add` return a `hints` entry for one outside the convention. See [Recommended VM layout](layout.md).

## Annotations

- Read-only tools set `readOnlyHint`.
- Write tools clear `readOnlyHint` and leave `destructiveHint` false.
- Destructive writes (`vm stop`, `vm exec`, `vm copy-file`, `vm remove`, `vm prune`, `auth clear`, `pool stop`, `pool drain`, `slots drain`, `slots role remove`, `slots preset remove`, `hooks remove`, `hooks test`) set `destructiveHint`.

## Secrets

Tool results and errors carry the same replies as the CLI. Secrets are reported only as `set` or `unset`.

`auth_set` takes `credential` plus `stdin` or `env`. The secret itself is never a tool argument. Standard input is the MCP transport, so pass `env` and set that variable on the `tartelet mcp serve` process.

## Running it

```sh
tartelet mcp serve
```

The process reads JSON-RPC messages on stdin, one per line, and writes JSON-RPC on stdout. Logs go to stderr.
