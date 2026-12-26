import UIKit

/// The app, or on the Mac its command line tool: `timetracker cli …` never
/// starts UIKit and never opens the store. It asks the running app instead.
@main
enum Main {
    static func main() {
        #if targetEnvironment(macCatalyst)
        if CommandLine.arguments.dropFirst().first == "cli" {
            CommandLineTool.run(Array(CommandLine.arguments.dropFirst(2)))
        }
        #endif
        UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
    }
}
