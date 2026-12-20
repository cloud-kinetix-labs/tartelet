# Release notes

One page per release, written from the point of view of the operator or agent who uses it. A note is added once every issue in the release is merged.

| Release | Issues | In one line |
|---|---|---|
| [Release 1 — Agentic Control Foundation](release-1.md) | #52–#57 | Pools, settings, credentials, VM list and `slots` guards from the `tartelet` command, with one JSON reply and one exit code per call |
| [Release 2 — Day-2 Ops & Guest Execution](release-2.md) | #58, #61–#64 | Event stream with replay, diagnostic bundles, guest address, readiness and `vm exec`, clone cleanup and an audit log |
| [Release 3 — Always-On Headless Host](release-3.md) | #59, #65, #66 | Headless daemon, pools and the `slots` plan restored at login, and an MCP server over the control commands |
| [Release 4 — Multi-Mac Runner Analytics & Advisory Tuning](release-4.md) | #76–#80 | Per-job and host resource samples, step and test timings, cache and selective-execution hooks, a fleet view across Macs, and ranked advisory recommendations |
| [Release 5 — Guardrailed Auto-Tuning](release-5.md) | #81 | An opt-in controller, off by default, that applies pool-count and VM-size advice inside limits you set and rolls back a change that made the pool worse |
| [Release 6 — Operator Polish & Backlog](release-6.md) | #67–#75 | Image inventory, file copy, SSH by VM name, hooks, keep-awake, shell completion, task status, role restart and read-only access |

Each note has three sections: **What's new**, **Try it** and **Safety & compatibility**. The commands are the ones the shipped `tartelet` helper lists; `tartelet help` and `tartelet schema` are the authority for flags, result shapes and error codes.
