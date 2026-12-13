#if DEBUG
import Foundation

/// Demo mode, for the README screenshots: the app runs on a pretend Bluetooth radio with two
/// made-up coolers and made-up readings, and never touches real Bluetooth, notifications or
/// permission prompts.
///
/// It is switched on by the launch argument `-PtarmiganDemo`, and only exists in Debug builds:
/// everything demo-related is inside `#if DEBUG`, so a Release build contains no trace of it
/// (CI checks that). `-PtarmiganDemoRoute settings` or `diagnostics` starts on that screen.
enum DemoMode {
    static let argument = "-PtarmiganDemo"
    static let routeArgument = "-PtarmiganDemoRoute"

    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains(argument)
    }

    /// The screens to start on, from `-PtarmiganDemoRoute <name>`.
    static var initialRoute: [RootView.Route] {
        let arguments = ProcessInfo.processInfo.arguments
        guard isActive, let index = arguments.firstIndex(of: routeArgument), index + 1 < arguments.count else {
            return []
        }
        switch arguments[index + 1] {
        case "settings": return [.settings]
        case "diagnostics": return [.settings, .diagnostics]
        default: return []
        }
    }
}
#endif
