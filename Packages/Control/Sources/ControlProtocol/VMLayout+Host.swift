import Foundation

/// The fifth place work can run: the host, bare metal with no VM between the job and the hardware. A project needs it for the
/// stages that touch what a guest is not given. Everything here is pure; the traits come from a flag or a detected project.
public extension VMLayout {
    enum Trait: String, CaseIterable, Sendable {
        /// Runs guests of its own, through Virtualization.framework or Hypervisor.framework.
        case hypervisor
        /// Talks to a USB device, such as an iPhone.
        case usb
        /// Signs or notarizes with identities held in the host's keychain.
        case keychain
        /// GPU, Metal or local-model performance matters.
        case gpu
        /// Installs a system extension.
        case systemExtension = "system-extension"
        /// Needs a privacy permission such as Full Disk Access or Accessibility.
        case privacy
        case bluetooth
        case camera
        case microphone
    }

    enum Stage: String, CaseIterable, Sendable {
        case build
        case unitTests = "unit-tests"
        case ci
        case e2e
        case release
    }

    struct StageVerdict: Encodable, Equatable, Sendable {
        /// `vm` when a guest can do the stage, `host` when the Mac itself must.
        public var runsOn: String
        public var stage: String
        public var reason: String
        public var traits: [String]
    }

    struct Reserve: Encodable, Equatable, Sendable {
        public var cpus: Int
        public var memoryGiB: Int
        public var reason: String
    }

    struct HostNeeds: Encodable, Equatable, Sendable {
        public var traits: [String]
        /// Where each trait was found, when it was read from a project.
        public var evidence: [String]
        /// What could not be read from the project, so the stages may be missing a trait. Empty when nothing was left out.
        public var notes: [String]
        public var stages: [StageVerdict]
        /// What the Mac keeps free for the stages that run on it; absent when no stage needs the host.
        public var reserve: Reserve?
    }

    /// The reasons a trait puts a stage on the host. A stage no trait names runs in a VM.
    private static let rules: [(trait: Trait, stage: Stage, reason: String)] = [
        (.hypervisor, .e2e, "A guest cannot run guests. Measured on an Apple M4 Max: Hypervisor.framework answers on the host, but "
            + "hv_vm_create fails inside a macOS guest (kern.hv_support is 0) even with the entitlement, and a Linux guest has no /dev/kvm. "
            + "A test that starts guests of its own runs on the host."),
        (.usb, .e2e, "A guest sees only virtual USB devices. Measured: the host lists 23 USB devices, a macOS guest lists a virtual keyboard "
            + "and digitizer, and Tart's only USB flag is --no-usb-accessories. A test against a device, such as an iPhone, runs on the host."),
        (.keychain, .release, "Signing identities live in the host's keychain. Measured: the host holds 6 valid code-signing identities and a "
            + "macOS guest holds 0, so signing and notarizing run on the host."),
        (.gpu, .e2e, "A guest has a paravirtual GPU, not the host's. Measured: a compute-bound Metal run is within 4% of the host and a "
            + "bandwidth-bound one is 20-35% slower, with an 8 GiB buffer cap, so a speed or local-model test runs on the host."),
        (.systemExtension, .e2e, "A guest has its own list of system extensions. Measured: the host has approved extensions, a macOS guest "
            + "lists 0, and a clone forgets an approval given in it, so a test of an extension runs where it is approved, the host."),
        (.privacy, .e2e, "Privacy grants belong to one machine. Measured: the host and a macOS guest keep separate TCC databases, so Full "
            + "Disk Access or Accessibility granted on the host does not carry over; a VM does the test only after the grant is baked into "
            + "its template."),
        (.bluetooth, .e2e, "A guest has no radio. Measured: the host has a Bluetooth controller that is on; a macOS guest reports a virtual one "
            + "that is off. A test with a Bluetooth device runs on the host."),
        (.camera, .e2e, "A guest has no camera. Measured: the host lists cameras and a macOS guest lists none, so a test that opens one "
            + "runs on the host."),
        (.microphone, .e2e, "A guest has a virtual sound device, not the host's microphone. Measured: the host lists its microphone and "
            + "a macOS guest only the virtual device, so a test that records runs on the host.")
    ]

    /// Where each stage of a project with these traits runs, and what the Mac keeps free for the ones that run on it.
    static func needs(traits: Set<Trait>, evidence: [String] = [], notes: [String] = [], host: HostPlace? = nil) -> HostNeeds {
        let ordered = Trait.allCases.filter(traits.contains)
        let stages = Stage.allCases.map { stage -> StageVerdict in
            let hits = rules.filter { $0.stage == stage && traits.contains($0.trait) }
            guard !hits.isEmpty else {
                return StageVerdict(
                    runsOn: "vm", stage: stage.rawValue, reason: "A VM does it: nothing this project uses needs the host's hardware.",
                    traits: []
                )
            }
            return StageVerdict(
                runsOn: "host", stage: stage.rawValue, reason: hits.map(\.reason).joined(separator: " "), traits: hits.map(\.trait.rawValue)
            )
        }
        let onHost = stages.contains { $0.runsOn == "host" }
        return HostNeeds(
            traits: ordered.map(\.rawValue), evidence: evidence, notes: notes, stages: stages,
            reserve: onHost ? reserve(for: traits, host: host) : nil
        )
    }

    /// The CPUs and memory the host keeps for its own stages: a share of the Mac, plus the guests a hypervisor test starts and
    /// room for a local model. Never more than half the Mac.
    static func reserve(for traits: Set<Trait>, host: HostPlace?) -> Reserve {
        var cpus = 4
        var memory = 16
        var parts = ["4 CPUs and 16 GiB for the stage itself and macOS"]
        if traits.contains(.hypervisor) {
            cpus += 2 * 4
            memory += 2 * 8
            parts.append("two guests of 4 CPUs and 8 GiB that the test starts, the most a Mac runs")
        }
        if traits.contains(.gpu) {
            memory += 16
            parts.append("16 GiB for a local model")
        }
        if let host {
            cpus = min(cpus, max(host.cpus / 2, 1))
            memory = min(memory, max(Int(host.memoryBytes >> 30) / 2, 1))
        }
        return Reserve(cpus: cpus, memoryGiB: memory, reason: parts.joined(separator: ", plus ") + ".")
    }
}
