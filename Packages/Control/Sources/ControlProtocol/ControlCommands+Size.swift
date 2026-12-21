import Foundation

/// `tartelet layout size`: a starting split of one Mac between dev and CI, read-only.
public extension ControlCommands {
    /// The range `--dev-share` takes.
    static let devShareRange = 0.1 ... 0.8

    /// `--dev-share` as a fraction, or nil when it was not given.
    static func devShare(_ invocation: ControlInvocation) -> Double? {
        invocation.strings["--dev-share"]?.first.flatMap(Double.init)
    }

    internal static let layoutSize: [ControlCommand] = [
        ControlCommand(
            ["layout", "size"],
            flags: [
                ControlFlag.bool("--dry-run", summary: "Accepted so every layout command reads alike; sizing never writes, with or without it."),
                ControlFlag(
                    "--target-queue-p90", value: "S", summary: "The 90th-percentile queue wait CI should stay under, in seconds. \(VMSizing.targetQueueP90Seconds) when not given.",
                    limits: 1 ... 86_400
                ),
                ControlFlag(
                    "--dev-share", value: "F", summary: "The share of the usable CPU and memory dev takes, 0.1 to 0.8. CI is sized first and dev takes what is left up to a cap when not given.",
                    kind: .string
                )
            ] + needsFlags,
            summary: "A starting split of this Mac between dev and CI: guests per role and their size, seat presets, pool counts and auto-tuning limits.",
            details: "Reads the host (CPUs, memory, the macOS guest limit, memory pressure, swap, `cpuOvercommit`), the pools and templates, "
                + "the guests running now, and job history and host samples when there are any. It proposes guests per role, the macOS seat "
                + "split as `slots` presets, CI pool counts, and floors and ceilings for auto-tuning, and writes nothing: each proposal comes with the "
                + "commands that would apply it, in `commands`, and the commands to validate and tune it, in `next`. With no history it says so and "
                + "uses stated defaults, each reported with its reason in `defaults`; with history it sizes from the measured queue wait, job times "
                + "and idle time, listed in `figures`. A pool needs \(VMSizing.minimumJobs) finished jobs to be sized from history. "
                + "No VM is proposed below a floor: when a dev VM at its floor beside one CI guest does not fit, `shortfall` says which resource is short, by how much and which guests would free it. "
                + "With `--needs` or `--project`, the CPU and memory the host's own stages need are kept off the budget first. "
                + "Memory pressure never goes past warning: guests are held to \(VMSizing.memoryComfortPercent)% of physical memory, "
                + "and an over-committed host is shed, never grown. `tartelet help layout` has the convention.",
            result: "{dryRun, basis:defaults|history, targetQueueP90Seconds, host:{where:host, cpus, memoryGiB, macOSSeatLimit, cpuOvercommit, "
                + "memoryPressure, swapUsedGiB?, guestVCPUs, guestMemoryGiB, macOSGuests, overCommitted, reasons}, "
                + "budget:{vcpus, memoryGiB, memoryCeilingGiB, fixedVCPUs, fixedMemoryGiB, hostVCPUs, hostMemoryGiB}, shortfall?:{resource:memory|cpu, unit, needed, available, toFree, stop:[{name, amount}], why}, hostStages?:{as layout check host}, roles:[{where:vm, role, system, count, vcpus, memoryGiB, "
                + "existing, note?}], seats:{limit, ciNight, ciDay, devSystem}, presets:[{name, pool, vms, when}], pools:[{where:vm, pool, count, "
                + "currentCount, maximum, template?, vcpus, memoryGiB, basis}], autotune:{macOSCount?, linuxCount?, vcpus, memoryGiB}, "
                + "defaults:[{name, value, reason}], figures:[{name, value}], commands:[{command, why}], next:[{command, why}], notes, "
                + "staleReferences:[{name, library, fix}]}",
            errors: LayoutErrors.reads
        )
    ]
}
