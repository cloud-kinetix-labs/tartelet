import ControlProtocol

/// The Macs the sizing tests judge.
enum VMSizingFixtures {
    static func size(_ vcpus: Int, _ gib: UInt64) -> VMSizing.Size {
        VMSizing.Size(vcpus: vcpus, memoryBytes: gib << 30)
    }

    /// A 16-core Mac with 128 GiB that nothing runs on.
    static var quietHost: VMSizing.Host {
        VMSizing.Host(cpus: 16, memoryBytes: 128 << 30)
    }

    /// The same Mac as it can be found: four guests holding 74 GiB, memory pressure at warning and 37 GiB of swap.
    static var overCommittedHost: VMSizing.Host {
        VMSizing.Host(cpus: 16, memoryBytes: 128 << 30, pressure: .warning, swapUsedBytes: 37 << 30)
    }

    static var overCommittedGuests: [VMSizing.Guest] {
        [
            VMSizing.Guest(name: "dev-mac-01", guest: .darwin, size: size(6, 32)),
            VMSizing.Guest(name: "mac-template-1", guest: .darwin, size: size(4, 16), managed: true),
            VMSizing.Guest(name: "dev-lnx-01", guest: .linux, size: size(4, 14)),
            VMSizing.Guest(name: "tools-vm", guest: .linux, size: size(4, 12))
        ]
    }

    static func pools(
        macOS: Int = 0, linux: Int = 0, macOSTemplate: Bool = false, linuxTemplate: Bool = false
    ) -> [VMLayout.System: VMSizing.Pool] {
        [
            .mac: VMSizing.Pool(configured: macOS, maximum: 2, template: macOSTemplate ? "ci-mac-01" : nil, templateSize: macOSTemplate ? size(4, 8) : nil),
            .lnx: VMSizing.Pool(configured: linux, maximum: 6, template: linuxTemplate ? "ci-lnx-01" : nil, templateSize: linuxTemplate ? size(4, 8) : nil)
        ]
    }

    /// Two weeks of jobs: a macOS queue that is long and a Linux one that is short.
    static var busyHistory: VMSizing.History {
        VMSizing.History(
            windowDays: 14,
            pools: [
                .mac: VMSizing.PoolHistory(
                    jobs: 140, queueWaitP90Seconds: 400, meanDurationSeconds: 600, peakArrivalsPerHour: 20,
                    peakMemoryP90Bytes: 6 << 30, cpuP90Percent: 280, jobSize: size(4, 8)
                ),
                .lnx: VMSizing.PoolHistory(
                    jobs: 60, queueWaitP90Seconds: 30, meanDurationSeconds: 300, peakArrivalsPerHour: 10,
                    peakMemoryP90Bytes: 3 << 30, cpuP90Percent: 160, jobSize: size(4, 8)
                )
            ],
            meanUtilization: 55, idleShare: 0.4, busiestHoursUTC: [14, 15, 16]
        )
    }

    /// Two weeks in which the Mac was mostly idle and nothing waited.
    static var idleHistory: VMSizing.History {
        VMSizing.History(
            windowDays: 14,
            pools: [
                .mac: VMSizing.PoolHistory(
                    jobs: 30, queueWaitP90Seconds: 10, meanDurationSeconds: 300, peakArrivalsPerHour: 2,
                    peakMemoryP90Bytes: 4 << 30, cpuP90Percent: 120, jobSize: size(4, 8)
                )
            ],
            meanUtilization: 12, idleShare: 0.9, busiestHoursUTC: [15]
        )
    }

    static func proposedGuestVCPUs(_ proposal: VMSizing.Proposal) -> Int {
        proposal.roles.reduce(0) { $0 + $1.count * $1.vcpus }
    }

    static func proposedGuestMemoryGiB(_ proposal: VMSizing.Proposal) -> Int {
        proposal.roles.reduce(0) { $0 + $1.count * $1.memoryGiB }
    }
}
