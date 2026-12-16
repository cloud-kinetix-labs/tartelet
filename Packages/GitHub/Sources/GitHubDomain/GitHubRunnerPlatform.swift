public struct GitHubRunnerPlatform: Equatable {
    public static let macOSARM64 = Self(os: "osx", architecture: "arm64")
    public static let linuxARM64 = Self(os: "linux", architecture: "arm64")

    public let os: String
    public let architecture: String
}
