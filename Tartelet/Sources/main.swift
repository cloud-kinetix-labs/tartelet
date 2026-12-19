import Foundation

if CommandLine.arguments.contains("--daemon") {
    DaemonRuntime.run()
} else {
    TarteletApp.main()
}
