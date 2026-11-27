import AppKit

/// Open Terminal (⌃⌥T by default): opens a new window of the chosen terminal app on the
/// current desktop. Launches the app if it isn't running.
///
/// "A new window" matters. Just activating an app whose windows are all on another desktop
/// makes macOS switch desktops (auto-swoosh). A brand-new window is created on the desktop
/// you're on, so it opens here. Each app gets its window a different way, all without extra
/// permissions (AppleScript would need Automation):
/// - Alacritty: `alacritty msg create-window`, a new window in the running process over its
///   IPC socket. If that fails (IPC turned off in its config), start a second instance.
/// - Terminal, iTerm2: open your home folder with the app, which opens a new window there.
/// - The rest: start a new instance (`open -n`), which opens with a window.
enum TerminalLauncher {
    struct Terminal {
        let bundleID: String
        let name: String
        let strategy: Strategy
    }
    enum Strategy { case alacrittyIPC, openHomeFolder, newInstance }

    static let known: [Terminal] = [
        Terminal(bundleID: "org.alacritty", name: "Alacritty", strategy: .alacrittyIPC),
        Terminal(bundleID: "com.apple.Terminal", name: "Terminal", strategy: .openHomeFolder),
        Terminal(bundleID: "com.googlecode.iterm2", name: "iTerm2", strategy: .openHomeFolder),
        Terminal(bundleID: "com.mitchellh.ghostty", name: "Ghostty", strategy: .newInstance),
        Terminal(bundleID: "com.github.wez.wezterm", name: "WezTerm", strategy: .newInstance),
        Terminal(bundleID: "net.kovidgoyal.kitty", name: "kitty", strategy: .newInstance),
    ]

    private static let key = "terminalBundleID"

    static var chosen: Terminal {
        get {
            let id = UserDefaults.standard.string(forKey: key)
            return known.first { $0.bundleID == id } ?? known[0]  // default: Alacritty
        }
        set { UserDefaults.standard.set(newValue.bundleID, forKey: key) }
    }

    static func url(of terminal: Terminal) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal.bundleID)
    }

    static var installed: [Terminal] { known.filter { url(of: $0) != nil } }

    static func openNewWindow() {
        let terminal = chosen
        guard let appURL = url(of: terminal) else {
            NSLog("Blossom: \(terminal.name) isn't installed; choose another terminal in Settings → General")
            NSSound.beep()
            return
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: terminal.bundleID)
            .contains { !$0.isTerminated }
        guard running else {
            // A fresh launch opens its first window on the current desktop.
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in }
            return
        }
        switch terminal.strategy {
        case .alacrittyIPC:
            let binary = appURL.appendingPathComponent("Contents/MacOS/alacritty")
            run(binary, ["msg", "create-window"]) { ok in
                if ok { activateSoon(terminal) } else { newInstance(appURL) }
            }
        case .openHomeFolder:
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([FileManager.default.homeDirectoryForCurrentUser], withApplicationAt: appURL,
                                    configuration: config) { _, _ in }
        case .newInstance:
            newInstance(appURL)
        }
    }

    private static func newInstance(_ appURL: URL) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in }
    }

    /// The new window exists on this desktop, so activating now brings it forward
    /// without switching desktops. The short delay lets the window appear first.
    private static func activateSoon(_ terminal: Terminal) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: terminal.bundleID)
                .first(where: { !$0.isTerminated }) else { return }
            TuckWindows.activate(app)
        }
    }

    /// Runs a helper off the main thread and reports success back on it.
    private static func run(_ executable: URL, _ arguments: [String], completion: @escaping (Bool) -> Void) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { p in
            let ok = p.terminationStatus == 0
            DispatchQueue.main.async { completion(ok) }
        }
        do {
            try process.run()
        } catch {
            NSLog("Blossom: couldn't run \(executable.path): \(error)")
            completion(false)
        }
    }
}
