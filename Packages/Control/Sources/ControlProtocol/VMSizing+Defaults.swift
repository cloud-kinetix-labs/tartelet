import Foundation

public extension VMSizing {
    /// Every default a proposal can lean on, with the value it states and the reason for it. `docs/layout.md` lists the same table.
    static func defaultEntry(_ name: String, value: String? = nil, reason: String? = nil) -> Reasoned {
        let entry = defaultTable[name] ?? Reasoned(name: name, value: "", reason: "")
        return Reasoned(name: name, value: value ?? entry.value, reason: reason ?? entry.reason)
    }

    /// What to run after applying a proposal: validate it against the history it will build, then tune.
    static let nextSteps = [
        VMSizing.Step(
            command: "tartelet analytics host --since 7d",
            why: "Check the host's utilization, idle time and queue depth against this proposal after a week of jobs."
        ),
        VMSizing.Step(
            command: "tartelet analytics steps --since 7d",
            why: "See which steps of a job take the time, and whether provisioning or the job itself is the wait."
        ),
        VMSizing.Step(
            command: "tartelet history import",
            why: "Bring finished jobs from GitHub into the local history, so the next sizing uses measured figures."
        ),
        VMSizing.Step(command: "tartelet analytics diagnose", why: "Read the ranked advice on pool mix, VM size and time of day from that history."),
        VMSizing.Step(command: "tartelet allocation check", why: "Judge a changed pool mix against the host's capacity before applying it."),
        VMSizing.Step(
            command: "tartelet analytics autotune run --dry-run",
            why: "Show what auto-tuning would change inside the limits above, and apply nothing."
        )
    ]

    static let defaultNames = [
        "memoryComfortShare", "shedShare", "swapAllowance", "devShareCap", "devShare", "devFloor", "guestSize.macOS", "guestSize.linux",
        "macOSCount", "linuxCountCap", "devSystem", "targetQueueP90", "meanJobTime"
    ]

    private static let defaultTable: [String: Reasoned] = Dictionary(
        uniqueKeysWithValues: [
            Reasoned(
                name: "memoryComfortShare", value: "\(memoryComfortPercent)% of physical memory",
                reason: "Guests hold at most this share, and never more than physical memory less the host reserve, so macOS keeps room for "
                    + "itself, its caches and your apps and memory pressure stays at normal on a quiet Mac."
            ),
            Reasoned(
                name: "shedShare", value: "\(shedPercent)% of the guest memory running now",
                reason: "Memory pressure is above normal or swap is above its allowance, so the proposal never grows: "
                    + "it sheds to this share of what guests hold now."
            ),
            Reasoned(
                name: "swapAllowance", value: "\(swapAllowanceBytes >> 30) GiB",
                reason: "Swap above this counts as memory pressure even when macOS reports normal. It is the allowance the capacity check already keeps for "
                    + "swap growth."
            ),
            Reasoned(
                name: "devShareCap", value: "\(devSharePercentCap)% of the usable CPU and memory",
                reason: "CI is sized first so its queue wait stays low, and dev takes what is left up to this share: "
                    + "one dev VM with agents and containers is bursty, not constant."
            ),
            Reasoned(
                name: "devShare", value: "",
                reason: "Given with --dev-share: dev is sized to it first and CI gets the rest."
            ),
            Reasoned(
                name: "devFloor", value: "\(devFloor.vcpus) vCPUs, \(devFloor.memoryGiB) GiB",
                reason: "The least a dev VM needs for a coding agent, a build and a few containers. "
                    + "A Mac too small for it beside any CI gets \(devFloorSmall.vcpus) vCPUs and \(devFloorSmall.memoryGiB) GiB."
            ),
            Reasoned(
                name: "guestSize.macOS", value: "\(defaultGuest.vcpus) vCPUs, \(defaultGuest.memoryGiB) GiB",
                reason: "No template or job history gives a macOS runner a size, so it gets what a typical build needs. A template or history replaces it."
            ),
            Reasoned(
                name: "guestSize.linux", value: "\(defaultGuest.vcpus) vCPUs, \(defaultGuest.memoryGiB) GiB",
                reason: "No template or job history gives a Linux runner a size, so it gets what a typical job needs. A template or history replaces it."
            ),
            Reasoned(
                name: "macOSCount", value: "both macOS seats",
                reason: "macOS jobs can run on nothing else and a Mac runs two macOS guests at most, so CI takes both whenever dev is not on macOS, and at "
                    + "night when it is."
            ),
            Reasoned(
                name: "linuxCountCap", value: "\(linuxCountWithoutHistory) guests",
                reason: "Linux guests take no macOS seat, but with no history there is no sign how many Linux jobs arrive, so the count stops here. History "
                    + "replaces it."
            ),
            Reasoned(
                name: "devSystem", value: "Linux",
                reason: "A Linux dev VM takes no macOS seat, so CI keeps both. A dev VM that already exists keeps its system."
            ),
            Reasoned(
                name: "targetQueueP90", value: "\(targetQueueP90Seconds) s",
                reason: "The 90th-percentile wait for a runner to pick a job up. Under two minutes a push does not feel stuck. --target-queue-p90 changes it."
            ),
            Reasoned(
                name: "meanJobTime", value: "\(defaultMeanJobSeconds / 60) min",
                reason: "History has finished jobs for this pool but no durations, so queueing is worked out for a ten-minute job."
            )
        ].map { ($0.name, $0) }
    )
}

extension VMSizing {
    /// The defaults and figures a proposal used, each once, in the order it first needed them.
    struct Ledger {
        var defaults: [Reasoned] = []
        var figures: [Figure] = []
        var notes: [String] = []

        mutating func usedDefault(_ name: String, value: String? = nil, reason: String? = nil) {
            let entry = VMSizing.defaultEntry(name, value: value, reason: reason)
            if let index = defaults.firstIndex(where: { $0.name == name }) {
                if value != nil {
                    defaults[index] = entry
                }
                return
            }
            defaults.append(entry)
        }

        mutating func figure(_ name: String, _ value: String) {
            figures.append(Figure(name: name, value: value))
        }

        mutating func note(_ text: String) {
            if !notes.contains(text) {
                notes.append(text)
            }
        }
    }
}
