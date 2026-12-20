# Release 5 — Guardrailed Auto-Tuning

An operator can let Tartelet apply its own pool-count and VM-size advice on one Mac, inside limits the operator sets, and have it undo a change that made the pool worse. It is off by default. Until it is turned on, and until limits are set for a pool count or a VM size, Tartelet changes nothing.

Milestone: Release 5, issue #81. It builds on `analytics diagnose` from [Release 4](release-4.md).

## What's new

- **An opt-in controller (#81).** Four commands control it: `tartelet analytics autotune status`, `tartelet analytics autotune enable`, `tartelet analytics autotune disable` and `tartelet analytics autotune run [--dry-run]`. While it is on, the app runs one pass every 15 minutes, in the menu-bar app and in the headless daemon. A pass takes the highest-ranked `poolRebalance` or `vmRightSize` recommendation for this Mac that passes every check, and applies at most one change. `run` makes a pass now. `run --dry-run` reports the decisions a pass would make, whether auto-tuning is on or off, and changes, saves and records nothing. Its decisions keep the action a real pass would take (`changed`, `rolledBack`, `cancelled`), and each `detail` ends "Dry run: nothing was changed." Where a real run would write a setting, a dry run asks `settings set --dry-run` instead, so a write a real run would have refused, such as a template rollback while that pool runs, is reported as the same `skipped` decision with reason `refused`.
- **Guardrails you set.** The limits are settings, and a pool count or VM size without limits is never changed:

  | Key | Takes | Default |
  |---|---|---|
  | `autotune.enabled` | `true` or `false` | `false` |
  | `autotune.macOS.count`, `autotune.linux.count` | `MIN-MAX` within the pool's maximum (2 for macOS), or empty | empty |
  | `autotune.vcpus`, `autotune.memoryGiB` | `MIN-MAX`, or empty | empty |
  | `autotune.templates` | the templates a VM size change may switch to | empty |
  | `autotune.cooldown`, `autotune.holdout` | a duration from `1m` to `90d`, such as `30m`, `6h` or `2d` | `24h` |
  | `autotune.regressionPercent` | 1 to 1000 | 50 |
  | `autotune.minimumConfidence` | 0 to 100, in percent | 50 |

- **A holdout, then a verdict.** After a change, nothing else changes until the holdout ends. The controller then runs `history import` and compares this Mac's finished jobs of the changed pool during the holdout with the same length of time before the change, and rolls the change back when queue wait or failures got worse (the rule is under Safety & compatibility).
- **Every decision is audited.** Each change, skip, keep, rollback and cancel goes into `tartelet audit` with its reason, detail and evidence. `status` shows the guardrails, the change in its holdout, the last decision, each target's cooldown and `nextEligibleAt` ([Analytics](../analytics.md#auto-tuning)).

## Try it

Set limits and a short cooldown and holdout, look before saving, then watch what a pass would do while the controller is still off:

```sh
tartelet settings set autotune.macOS.count 1-2 autotune.cooldown 6h autotune.holdout 6h --dry-run
tartelet settings set autotune.macOS.count 1-2 autotune.cooldown 6h autotune.holdout 6h
tartelet analytics autotune status
tartelet analytics autotune run --dry-run
```

Turn it on, make a pass now, and read what it decided:

```sh
tartelet analytics autotune enable
tartelet analytics autotune run
tartelet analytics autotune status
tartelet audit --last 10
```

`tartelet analytics autotune disable` turns it off at once: values stay as they are and a change in its holdout is no longer judged. `tartelet settings set autotune.enabled false` does the same at the next run.

## Safety & compatibility

**Exit codes.** The earlier tables still hold. New in this release:

| Exit | Code | When |
|---|---|---|
| 1 | `disabled` | `run` while auto-tuning is off. `run --dry-run` still answers |
| 1 | `busy` | `run` or `enable` while another pass is deciding. Nothing was changed |
| 1 | `stateUnreadable` | `run` or `enable`: the controller's state file cannot be read, so it cannot tell whether a change is in its holdout. Nothing was changed. `disable` still works |
| 2 | `invalidValue` | `settings set` with an `autotune.*` value outside its range |
| 77 | `readOnly` | `enable`, `disable` or `run` from a caller with read-only access, `run --dry-run` included |
| 69 | `not-running` | Any `autotune` command, because each needs the app |

**Read-only versus owner access.** A caller with read-only access may run `analytics autotune status`. Every other `autotune` command is a write and is refused ([Read-only control access](../control-access.md)).

**What it changes, and only this.**

- A pool count, written with `settings set <pool>.count`; or both counts of a same-host pool mix, taken from `allocation apply`'s review, each inside its limits; or a pool's `template`, for a VM size change. It touches nothing else and acts only on advice for this Mac.
- A VM size change switches a pool to a template named in `autotune.templates` whose vCPUs and memory equal the clamped advice, and only while that pool is stopped. Otherwise it is skipped as `noMatchingTemplate` or `poolRunning`.
- Every change passes the capacity check a pool start makes, over the VMs running now plus the ones the change adds, so the macOS guest limit holds. A target is not changed again until its cooldown has passed, and a value a rollback rejected is not applied again until `analytics autotune enable` runs.
- The controller saves its state, with the new holdout, before it writes the setting. If that save fails, nothing changes (`stateUnwritable`). Right before the write it reads the limits and the setting again, and skips if either changed during the pass (`limitsChanged`, `staleAdvice`).
- The first move from a value outside the limits goes to the nearest limit, even past the advice, because the limits are the operator's floor and ceiling.

**The rollback rule.** When a holdout ends, the controller compares this Mac's finished jobs of the changed pool during the holdout with the same length of time before the change. It rolls the change back through `settings set` when:

- queue wait at p75 is worse by more than `autotune.regressionPercent`, where a wait under 60 seconds counts as 60 seconds, so a quiet pool never reads as a regression (`queueWaitRegression`);
- or the failure rate, counting `failure`, `timed_out` and `startup_failure`, is worse by more than that percentage, where a rate under 5% counts as 5%, and at least 3 more jobs failed than the earlier rate predicts (`failureRateRegression`);
- or 20 or more jobs finished before the change, and fewer than 20 and fewer than a quarter as many finished during the holdout (`throughputDrop`), which is how a pool that stopped taking jobs shows.

Otherwise, with fewer than 20 jobs on either side, the change is kept as `insufficientEvidence`. If the import fails or job history cannot be read, the change stays in its holdout and is judged on a later run (`historyUnavailable`). A rollback restores the exact value the controller changed from, even when that value was outside the limits. It leaves alone a value someone changed since (`changedSince`), and a previous value the limits allowed when the change was made but forbid now, because someone tightened them during the holdout (`outsideLimits`). A template rollback waits until its pool stops and is retried on each pass.

**Turning it off.** `disable` and `autotune.enabled false` stop further changes and rollbacks and leave the current values as they are. While off, a pass only cancels a change that is in its holdout.

**Compatibility.** The new commands and keys are additions. With `autotune.enabled` at `false` and no limits set, which is how every existing install starts, nothing changes.

**Limits that remain.**

- Auto-tuning changes pool counts and, through templates, VM size. It does not change workflows, hosts or other settings, and it never acts on another Mac's advice (`otherHost`).
- With fewer than 20 finished jobs on either side of a change, the queue-wait and failure rules do not judge it and the change is kept as `insufficientEvidence`; only a throughput collapse (`throughputDrop`) is rolled back. A bad change on a quiet pool therefore stays until someone reads `status` or `audit`.
- The 20-job minimum, the 60-second queue-wait floor, the 5% failure floor and the 3-extra-failures margin are fixed in this release. The settings are `regressionPercent`, `cooldown`, `holdout` and `minimumConfidence`.
- The recommendations it applies carry the limits listed in [Release 4](release-4.md#safety--compatibility): thresholds are first estimates and have not been tuned on real fleet data.
- The automated checks run the shipped binary with a movable clock and GitHub history served from a stand-in, plus the stand-ins described in [Release 1](release-1.md#safety--compatibility). No real cooldown or holdout has been waited out on a real pool.
