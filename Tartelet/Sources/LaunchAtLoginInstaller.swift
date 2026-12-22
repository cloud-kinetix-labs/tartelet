import Foundation

/// Writes or removes the LaunchAgent that starts the headless daemon at login.
enum LaunchAtLoginInstaller {
    static let label = "dk.shape.Tartelet.daemon"
    static let fileName = "dk.shape.Tartelet.daemon.plist"

    static func apply(_ enabled: Bool) throws {
        let url = plistURL()
        if enabled {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try plistBody().write(to: url, atomically: true, encoding: .utf8)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    static func plistURL() -> URL {
        homeDirectory().appending(path: "Library/LaunchAgents/\(fileName)")
    }

    private static func homeDirectory() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let fixed = environment["CFFIXED_USER_HOME"], !fixed.isEmpty {
            return URL(fileURLWithPath: fixed, isDirectory: true)
        }
        if let home = environment["HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    private static func plistBody() -> String {
        let binary = xml(Bundle.main.executableURL?.path ?? CommandLine.arguments[0])
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(label)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(binary)</string>
            <string>--daemon</string>
            <string>--login</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>ExitTimeOut</key>
          <integer>45</integer>
        </dict>
        </plist>

        """
    }

    private static func xml(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
