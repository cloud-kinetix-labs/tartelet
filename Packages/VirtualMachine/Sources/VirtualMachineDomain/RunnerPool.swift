import GitHubDomain

/// The two independently sized runner pools that share one host, GitHub connection and Tart library.
public enum RunnerPool: String, CaseIterable, Codable, Identifiable, Sendable {
    case macOS
    case linux

    public var id: Self {
        self
    }

    public var platform: GitHubRunnerPlatform {
        switch self {
        case .macOS:
            .macOSARM64
        case .linux:
            .linuxARM64
        }
    }

    public var guestOS: GuestOS {
        switch self {
        case .macOS:
            .macOS
        case .linux:
            .linux
        }
    }

    public var title: String {
        switch self {
        case .macOS:
            "macOS"
        case .linux:
            "Linux"
        }
    }
}
