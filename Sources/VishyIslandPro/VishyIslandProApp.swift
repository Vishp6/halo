import SwiftUI

/// The single entry point. The real work happens in `AppDelegate`; the
/// SwiftUI `App` only exists so we get a well-behaved, main-actor entry point.
/// `Settings { EmptyView() }` is a placeholder scene that never opens a window.
@main
struct VishyIslandProApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        if CommandLine.arguments.contains("--diagnose") {
            Diagnostics.run()
            exit(0)
        }
        if CommandLine.arguments.contains("--update-test") {
            Task.detached {
                let code = await UpdateEngine.commandLineTest()
                exit(code)
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--db-check") {
            NotificationDatabaseWatcher.check()
            exit(0)
        }
    }

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
