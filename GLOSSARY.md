# Tartelet

Tartelet runs self-hosted GitHub Actions jobs in Tart virtual machines on one Mac, and splits that Mac's two macOS seats among runner pools and persistent VMs.

Use these terms in issues, specs, tests, and reviews. When a definition names another term, that term is bold.

## Host and guests

**Host**:
The Mac Tartelet runs on. Capacity, seats, and guest inventory are judged against this machine.
_Avoid_: server, node, worker (when the Mac itself is meant)

**Tart**:
The CLI that clones, runs, lists, and deletes the virtual machines Tartelet manages. Tart uses Apple's Virtualization framework.
_Avoid_: hypervisor (when Tart the tool is meant)

**Tart home**:
The folder that holds one Tart library. The selected Tart home is where runner templates and clones live; the default is `~/.tart`.
_Avoid_: VM folder, disk image path
_Not to be confused with_: another **Library** on the same Mac.

**Library**:
One Tart home, identified by its absolute path. Two libraries may hold a machine of the same name.
_Avoid_: store, catalog

**Template**:
The stopped Tart machine a **Runner Pool** clones for each job. The pool never runs the template itself for a job.
_Avoid_: base image, golden image, source VM
_Not to be confused with_: a **Persistent Copy**, which is cloned once and kept.

**Clone**:
A Tart machine copied from a **Template** for one job, then deleted. The next job gets a fresh clone.
_Avoid_: snapshot, instance (when the Tart copy is meant)

**Guest**:
A running virtual machine on the **Host**, with an OS, CPU count, and memory size. A guest may belong to Tart, to a **Launcher VM**, or to a process outside Tart.
_Avoid_: container, worker
_Not to be confused with_: a stopped Tart machine, or a **Manual VM** row that is not running.

**Guest name**:
The name a **Launcher VM** uses to claim its own running guest, such as a QEMU `-name`. An exact match shows that guest on the launcher's row.
_Not to be confused with_: the launcher's own name, which is used only when no guest name is set.

## Runner pools

**Runner Pool**:
One of Tartelet's two fleets, `macOS` or `linux`. Each pool has its own template, count, labels, and SSH login, and both share the host, the GitHub connection, and one capacity admission.
_Avoid_: pool (alone), when the **External Pool** or the CI **local-pool** could be meant

**macOS pool**:
The **Runner Pool** for macOS ARM64 guests. It may run at most two machines, and those guests take **Seats**.
_Avoid_: Mac fleet, Apple pool

**Linux pool**:
The **Runner Pool** for Ubuntu ARM64 guests. Its saved count is capped by the host's core count; Linux guests do not take a **Seat**.
_Avoid_: Ubuntu pool

**Fleet**:
One pool's replacement loops. Each loop admits a start, clones the template, runs one job, deletes the clone, and repeats until the pool is draining or stopped.
_Avoid_: cluster, swarm

**Fleet slot**:
One named replacement position in a **Fleet**, cloned as `<template>-<n>`. The fleet deletes only clones it created under those names.
_Avoid_: seat, worker slot
_Not to be confused with_: **Slots**, the seat-splitting feature, or a **Reservation** key.

**Ephemeral Runner**:
A GitHub Actions self-hosted runner registered with `--ephemeral` inside a guest. It runs one job, removes itself, and the guest then shuts down.
_Avoid_: agent, worker, persistent runner
_Not to be confused with_: the **Clone** that hosts it, or a GitHub-hosted runner.

**Drain**:
Stopping a **Runner Pool** so running jobs finish and no replacement starts. The other pool keeps recycling. A runner still waiting for a job keeps its machine until it exits.
_Avoid_: kill, force stop, pause
_Not to be confused with_: `tartelet slots drain`, which lowers the **External Pool**'s seats in the **Plan**.

**Recycle**:
The teardown after a job: the guest exits, the clone is confirmed deleted, and that **Fleet slot** may be admitted again.
_Avoid_: reboot, refresh

**Runner scope**:
Whether runners and job history target a GitHub organization or one repository.
_Avoid_: org mode, repo mode (as product names)

**Labels**:
The runner labels a pool advertises. Defaults are `tartelet` for the macOS pool and `tartelet-linux` for the Linux pool. With GitHub's default labels enabled, a pool also advertises `self-hosted`, its OS, and `ARM64`.
_Avoid_: tags, selectors

**Served elsewhere**:
The setting that this Mac does not run **Runner Pools**. Pools stay stopped; **Manual VMs** and **Slots** are separate.
_Avoid_: disabled, maintenance mode

## Manual and launcher VMs

**Manual VM**:
A persistent machine Tartelet lists beside the **Runner Pools**. The app stores a reference only. Removing the reference never deletes the machine, and a fleet never clones or recycles it.
_Avoid_: pet VM, static VM, sidecar
_Not to be confused with_: a pool **Clone**.

**Ownership**:
How Tartelet treats a **Manual VM**: `external`, `persistentCopy`, or `launcher`.
_Avoid_: type, kind (when this three-way split is meant)

**External**:
A Tart machine in another **Library**. Tartelet lists it and can bring its window forward. Its own controller starts and stops it.
_Avoid_: foreign VM, unmanaged VM
_Not to be confused with_: an **External guest** in the capacity reading, or the **External Pool**.

**Persistent Copy**:
A stopped Tart copy Tartelet created in the selected library. Tartelet starts it and asks it to shut down, keeps its disk, and never deletes it as a runner clone.
_Avoid_: snapshot, adopted clone

**Launcher VM**:
A **Manual VM** another tool runs. Tartelet starts it, asks it to stop, and reads its state only through the saved start, stop, and status commands.
_Avoid_: QEMU VM, custom VM, helper VM
_Not to be confused with_: **Tart**, or a Tart machine the launcher happens to run.

**Hidden by launcher**:
A Tart machine left off the manual list because a **Launcher VM** claims its name. When the claim may be a different machine, the listing says so instead of dropping it silently.
_Avoid_: duplicate, alias

**VM layout**:
The recommended way to name and arrange a Mac's VMs: names of the form `<role>-<os>-<NN>`, one `dev-` VM, one `ci-` template and an `agt-` VM only when an agent must not see the operator's keys, plus a `run-` or `qa-` VM only when you need one. Work runs on the host (bare metal) or in a VM, and the layout says which stages need the host. `tartelet help layout` prints it, `tartelet layout check` compares a Mac with it, and `tartelet layout plan --dry-run` lists the steps to reach it. A name outside it is never refused.
_Avoid_: naming policy, standard (when the advice is meant)
_Not to be confused with_: a **Plan** of seats.

**Layout role**:
The `dev`, `ci`, `agt`, `run` or `qa` in a VM's name under the **VM layout**: interactive work, a **Template** whose per-job copies run CI, an autonomous agent kept away from the operator's keys, a long-lived machine you rely on staying up, or a persistent signed-in test guest that agents claim one at a time.
_Not to be confused with_: a slots **Role**, a VM tagged so a **Plan** can give it a **Seat**. A VM can be both.

**Protection**:
A mark on a **Manual VM**, **Launcher VM** or **Template** that makes `vm remove` refuse to drop it. `tartelet vm protect` sets and clears the mark. A **Role** that holds a **Seat**, and a template a saved pool setting names, are refused even without the mark.
_Avoid_: lock, pin

## Seats and Slots

**Seat**:
One of the two concurrent macOS guest places Apple allows on a **Host**. A macOS guest that is running, starting, stopping, or unreadable holds a seat, whoever started it. Linux guests stay outside this limit.
_Avoid_: slot, license, VM quota
_Not to be confused with_: a **Fleet slot**.

**Slots**:
The feature, and the `tartelet slots` commands, that split the Mac's two **Seats** among the **External Pool**, **Role** VMs, and unused seats. Every switch is a command; nothing moves a seat on its own. A role whose restart setting is on may be started again after an unexpected stop, while the plan still gives it that seat.
_Avoid_: scheduler, orchestrator
_Not to be confused with_: a **Fleet slot**.

**Plan**:
The seat split in force, stored in `Slots/plan.json`. It names how many seats the **External Pool** may use and which **Role** VMs hold the rest.
_Avoid_: schedule, config, desired state (as the noun)

**Generation**:
The monotonic revision of a **Plan**. Each plan write saves a new generation. `--if-generation N` lets a write go ahead only while that generation is still in force. The **External Pool** reports the generation it has applied. The app carries a generation out only until it settles.
_Avoid_: Lease, version, revision, epoch
_Not to be confused with_: **Schema**, which versions a JSON file format. This repository has no Lease type. A capacity hold is a **Reservation**.

**Settled**:
A **Generation** whose plan matches what is running. Once settled, the app stops acting on it. A role started or stopped by hand afterwards stays that way until the next write, unless that role's restart setting is on and the role stopped unexpectedly while the plan still gave it a seat.
_Avoid_: converged, applied (when the app's own carry-out is meant)
_Not to be confused with_: **Applied Generation**, which is the external pool's report.

**Carry-out**:
The app's work of starting and stopping **Role** VMs until the current **Generation** settles. It never forces a stop, and it never stops a guest that is not a role.
_Avoid_: reconcile, apply, enforce

**Role**:
A macOS **Manual VM** or **Launcher VM** tagged so a **Plan** can give it a **Seat**. A role keeps its disk across switches.
_Avoid_: persona, profile, dedicated VM

**Preset**:
A named seat split saved for later and applied with `tartelet slots use`.
_Avoid_: profile, template (when a saved split is meant)

**External Pool**:
A runner stack on the same Mac that is not Tartelet's own **Runner Pool**. It reads `plan.json`, obeys that generation's macOS cap, and writes `external-pool.json`.
_Avoid_: pool (alone), third-party runners, CI pool
_Not to be confused with_: Tartelet's **macOS pool**, whose started count also consumes **Seats**.

**Applied Generation**:
The newest **Plan** generation whose macOS cap the **External Pool** promises to obey for every start it begins from then on.
_Avoid_: acked version, synced generation

**Off**:
A **Seat** the **Plan** leaves unused.
_Avoid_: free, idle, spare (when the plan's unused seat is meant)

**Own pool seats**:
The seats Tartelet's own **macOS pool** takes while that pool is started. A slots split must leave room for them.
_Avoid_: reserved runners, internal pool

## Capacity

**Host Snapshot**:
A point-in-time reading of the host: CPUs, memory, memory pressure, running guests, and the volumes that hold the VM library, Tart cache, and startup drive.
_Avoid_: metrics, telemetry dump

**Admission**:
The shared check that decides whether one more guest may start. A start the host cannot take waits; the saved pool counts do not change.
_Avoid_: scheduler, quota check

**Reservation**:
The capacity hold **Admission** places on a slot name from the moment a start is admitted until that guest is confirmed deleted, or was never created.
_Avoid_: Lease, lock, booking
_Not to be confused with_: **Allocation**, which suggests pool counts from job history.

**Admission Claim**:
The unique token for one **Reservation**. A later start of the same slot gets a new claim, so a late release cannot free its successor's reservation.
_Avoid_: Lease, handle, ticket

**Committed**:
The managed guests already reserved, counted in the capacity budget beside external guests and the proposed start.
_Avoid_: allocated, used

**External guest**:
A running guest Tartelet does not manage, counted in the host reading and not in **Committed**.
_Avoid_: foreign VM
_Not to be confused with_: **External** ownership of a **Manual VM**.

**Capacity Estimate**:
A read-only judgment of whether the host fits the saved pool counts, or counts given to `tartelet capacity`. It reserves, starts, and saves nothing.
_Avoid_: forecast, dry-run start

**CPU overcommit**:
How many virtual CPUs the capacity policy may promise per physical core. One keeps every guest on its own core.
_Avoid_: CPU steal, hyperthreading

## Job history and allocation

**Job History**:
The local record of fleet lifecycle events and imported GitHub job attempts, kept in a rolling 28-day window. Recording never blocks a runner start. `tartelet history` reads what is already stored. `tartelet history import` reads eligible jobs from GitHub into that record.
_Avoid_: audit log, metrics, Actions log

**Job Record**:
One attempt of one GitHub job a pool could take. It keeps timing, routing, the job name, step timings, and a JUnit summary when import found a test-report artifact. It keeps no output, commit, command arguments, or credentials. A job without a JUnit artifact is marked as having no test data. A re-run is a new job ID.
_Avoid_: build, workflow run (when one job attempt is meant)

**Pool Routing**:
The labels and runner-name prefix that decide which jobs a **Runner Pool** owns.
_Avoid_: matcher, filter

**Ran here**:
A **Job Record** flag: one of this host's runners ran the job, rather than another worker with the same labels.
_Avoid_: local, ours

**Allocation**:
The history replay that compares **Runner Mixes** and may suggest new pool counts. Saving a suggestion writes the two saved counts and starts or stops nothing.
_Avoid_: Reservation, scheduling, autoscaling
_Not to be confused with_: **Reservation**, which holds host capacity for one start.

**Runner Mix**:
A pair of saved counts, macOS and Linux, judged together against the host.
_Avoid_: allocation, capacity plan

**Allocation Review**:
The Settings flow that replays history, shows a suggestion, checks that the proposed mix fits, and saves only when the operator confirms.
_Avoid_: wizard, optimizer

**Resource Telemetry**:
Continuous samples of host and runner-VM CPU, memory, swap, disk I/O and network I/O, kept beside **Job History** for 28 days. `tartelet analytics job` and `tartelet analytics host` read those samples and change nothing. A metric that could not be read is unavailable, never zero.
_Avoid_: metrics dump, APM, profiler

**Wait Decomposition**:
The split of one job's delay into upstream workflow dependency wait, runner-pool queue wait, and VM clone, boot and readiness overhead. `tartelet analytics steps` and `tartelet analytics tests` report totals and p50/p90 per pool. A part that cannot be determined is unknown, with a reason.
_Avoid_: latency budget, queue time (when the three-part split is meant)

**Cache and selective-execution hooks**:
Opt-in reports a workflow or runner image submits to Tartelet on the **Host**: cache hit, partial restore or miss, and jobs skipped or test runs reduced because declared paths were unchanged. Off by default. `tartelet analytics cache` and `tartelet analytics selective` read the stored reports and change nothing. Reports stay beside **Job History** for 28 days and keep no secrets.
_Avoid_: APM, metrics dump, cache plugin

**Analytics Snapshot**:
One **Host**'s export of jobs that ran there, their queue wait and duration, resource summaries, and hourly utilization and idle time. `tartelet analytics snapshot` writes no secrets. Schema version 1.
_Avoid_: dump, backup, Tart snapshot

**Fleet Store**:
The local store that imports **Analytics Snapshots** from this **Host** and from each Mac named in the hosts file. Jobs are matched across hosts by repository and job ID. `tartelet analytics fleet` reads it. A host that is unreachable, stale or outside the local network is reported, and partial data is labelled partial.
_Avoid_: cloud metrics, hosted aggregator

## Control plane

**Control Socket**:
The Unix socket the running Tartelet process listens on, `control.sock` in its Application Support folder. `TARTELET_CONTROL_SOCKET` overrides the path. The user the process runs as may connect and write. `control.readOnlyUsers` grants named local users read-only access; every write from those callers is refused. The **Daemon** and the menu-bar app never own it at the same time.
_Avoid_: IPC port, RPC endpoint, HTTP API

**Control Protocol**:
One JSON line from the command to the app, one JSON line back, then the connection closes. The current protocol number is 1. `tartelet events` is the exception: a successful stream is NDJSON, one event object per line.
_Avoid_: REST, gRPC, JSON-RPC

**`tartelet`**:
The command embedded in the app bundle at `Contents/Helpers/tartelet`. It answers `help`, `schema`, `version`, `completion`, `mcp serve`, and `daemon start` itself and forwards every other command over the **Control Socket**.
_Avoid_: CLI tool, agent, daemon
_Not to be confused with_: the **Tartelet** app, or the **Daemon**.

**Tartelet**:
The macOS app. It owns the pools, manual VMs, slots plan, settings, and the control server. The same binary can run as the menu-bar app or as the **Daemon**.
_Avoid_: the service, the backend

**Daemon**:
Tartelet running with `--daemon`: no menu-bar UI, the same **Control Socket**, pools, settings, and credentials as the menu-bar app. `tartelet daemon start` launches it; `tartelet daemon stop` drains pools and releases the socket. With **Launch at login** on, the daemon also starts at login with `--login` and restores pools and the slots plan.
_Avoid_: service, agent, background app
_Not to be confused with_: the `tartelet` command.

**Control Service**:
The app object that runs each forwarded command through the same pools, manual VMs, history, and slots objects the Settings window and menu bar use.
_Avoid_: API server, handler

**Operation**:
A long-running change the app is still carrying out after a command returns, such as a **Slots** plan being applied, a **Runner Pool** draining, or a history import. `tartelet tasks` lists operations. A command that ends pending reports the operation id.
_Avoid_: job, task (when the `tasks` command's operations are meant)
_Not to be confused with_: a GitHub Actions job, or a **Job Record**.

**Schema**:
The `tartelet schema` listing of commands, flags, machine-readable result and error schemas, and error codes. `mcp serve`, `completion`, and `events` are listed there as CLI-only. In slots files, `schema` is also the JSON format version; a reader refuses a version it does not know.
_Avoid_: API spec, OpenAPI
_Not to be confused with_: **Generation**.

**Audit Log**:
The bounded record of control-socket writes, kept across app restarts. Each entry names the command, its non-secret arguments, the caller, the outcome, and the plan generation before and after a **Slots** write. `tartelet audit` reads it. Secret values are never stored.
_Avoid_: job history, event stream
_Not to be confused with_: **Job History**, which records fleet lifecycle and GitHub jobs.

**Hook**:
A saved host command Tartelet runs when a documented lifecycle event happens, such as a **Runner Pool** starting or a `slots` generation settling. `tartelet hooks` lists, saves, removes and tests them. A hook runs for at most 30 seconds, and its failure never changes **Runner Pool** or **Slots** behaviour.
_Avoid_: callback, webhook, plugin
_Not to be confused with_: the guest **Pre-run script** and **Post-run script**, or **Cache and selective-execution hooks**.

## GitHub, SSH, and guest setup

**GitHub App**:
The GitHub App whose ID and private key Tartelet stores in the Keychain. It mints runner registration tokens and, when asked, reads job history.
_Avoid_: personal access token, bot account

**Registration Token**:
The short-lived GitHub token a guest uses to register one **Ephemeral Runner**.
_Avoid_: PAT, runner secret

**SSH credentials**:
The guest username and password for one **Runner Pool**, stored in the Keychain. The macOS and Linux pools keep separate logins.
_Avoid_: host SSH keys, deploy key

**Cache share**:
The host folder Tart mounts into every guest Tartelet runs. A Linux guest sees it only if the guest mounts the share. The cache is shared between jobs.
_Avoid_: volume, bind mount (as the product name)

**Post-boot script**:
`~/.tartelet/post-boot.sh` in the guest, run after SSH connects and before runner setup.
_Avoid_: cloud-init, bootstrap

**Pre-run script** and **Post-run script**:
`~/.tartelet/pre-run.sh` and `~/.tartelet/post-run.sh`, wired as the runner's job-started and job-completed hooks.
_Avoid_: workflow step, composite action

**Template editor**:
An interactive `tart run` of the macOS **Template** from Settings, used to prepare the template. It is not a runner guest.
_Avoid_: debug VM, console

## Settings and UI

**Application UI mode**:
Whether Tartelet shows in the Dock, the menu bar, or both.
_Avoid_: window mode, headless

**Configuration state**:
Whether a **Runner Pool** is ready to start: template, SSH login, GitHub App, and scope names are set, or the Mac is **Served elsewhere**.
_Avoid_: health, status (when this readiness check is meant)

**Keep awake**:
The setting that makes Tartelet prevent idle system sleep while a **Runner Pool** or a **slots** **Role** VM it manages is running. `tartelet status` reports whether that hold is active.
_Avoid_: caffeinate, insomnia, sleep lock

**Launch at login**:
The setting that starts Tartelet's **Daemon** after login, without the menu-bar UI. A login-time start restores **Runner Pools** to the started or stopped state they had before the restart, and keeps the saved **Slots** **Plan** in force.
_Avoid_: login item (when the Tartelet setting is meant), autostart

## Verification and CI

**CI step list**:
`scripts/ci/steps.yml`, the ordered checks a pull request gets. Workflows run those steps through `scripts/ci/run`, and `parity` fails when the workflows drift from the list.
_Avoid_: pipeline, Makefile

**xcode-27**:
The GitHub image name PR jobs use by default. It carries the pinned Xcode beside the image's own default.
_Avoid_: macos-latest, GitHub runner (when this image is meant)

**local-pool**:
The self-hosted CI runner labels `self-hosted`, `local-pool`, and `macos`. A same-repository pull request labeled `ci:local` sends SwiftLint, PackageTests and SignedAppBuild there. A fork's pull request stays on **xcode-27**.
_Avoid_: pool (alone), on-prem CI
_Not to be confused with_: a **Runner Pool** or the **External Pool**.

**ci:local**:
The label that routes all three CI jobs on a same-repository pull request to **local-pool**. After changing the label, push a commit or close and reopen the pull request to start a new run.
_Avoid_: self-hosted (as the label name)

**Slots check**:
`scripts/slots-check.sh`, the CI step that runs the slots planner, slots files, and slots commands with fakes in place of Tart, VMs, and the external pool. It needs no Tart and no VM.
_Avoid_: integration test, e2e

**Cloud macOS**:
A managed macOS VM without nested virtualization (`kern.hv_support = 0`). It can compile, lint, run package tests, talk to a **Control Socket**, and build an ad-hoc signed app. It cannot boot a Tart guest.
_Avoid_: simulator, GitHub Actions (as the host class)
_Not to be confused with_: **xcode-27**, which is a CI image name, or a **Bare-metal host**.

**Bare-metal host**:
An Apple Silicon Mac with hypervisor support (`kern.hv_support = 1`). Live Tart guests, live guest SSH, a two-**Seat** handoff, Developer ID signing, notarization, and the real Keychain access group can be proven only here.
_Avoid_: production Mac, runner Mac
_Not to be confused with_: **Cloud macOS**. This repository does not name a host `mac-alpha`; do not treat that hostname as a product type.

## Names that overlap

| Say | When you mean | Do not use it for |
| --- | --- | --- |
| **Seat** | One of the two macOS guest places on the Mac | A **Fleet slot** or a slots command |
| **Slots** | The seat-splitting feature and `tartelet slots` | A fleet clone name such as `template-1` |
| **Fleet slot** | A runner pool's named clone position | A **Seat** |
| **Runner Pool** | Tartelet's macOS or Linux fleet | The **External Pool** or CI **local-pool** |
| **External Pool** | The other runner stack that reads `plan.json` | Tartelet's own macOS pool |
| **Generation** | A **Plan** revision | A file **Schema**, or a Lease |
| **Reservation** | Capacity held for one start | **Allocation** of pool counts |
| **Allocation** | A history-based suggestion of pool counts | A capacity **Reservation** |
| **Drain** | A **Runner Pool** finishing jobs with no replacement | `slots drain`, unless that command is named |
| **Shut Down** | Asking a **Manual VM** to stop, never killing it | Draining a runner pool |
| **Role** | A VM tagged so a **Plan** can give it a **Seat** | A **Layout role** (`dev`, `ci`, `agt`, `run`, `qa`) |
| **Layout role** | The `dev`, `ci`, `agt`, `run` or `qa` in a VM's name | A slots **Role** |
| **Launcher VM** | A VM driven by saved shell commands | Tart itself |
| **Guest** | A running VM | A stopped template or a manual-VM reference |
| **Cloud macOS** | A Mac VM that cannot run Tart guests | The `xcode-27` image name |
