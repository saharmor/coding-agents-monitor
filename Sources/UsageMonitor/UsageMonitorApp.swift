import SwiftUI
import UsageCore

@main
struct UsageMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var store = UsageStore()
    private var panel: FloatingPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--uninstall") {
            uninstallAndExit()
        }
        if CommandLine.arguments.contains("--check-codex-usage") {
            diagnosticReader = CodexAccountReader()
            diagnosticReader?.read { result in
                switch result {
                case .success(let snapshot):
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .secondsSince1970
                    if let data = try? encoder.encode(snapshot) {
                        print(String(decoding: data, as: UTF8.self))
                    }
                    exit(0)
                case .failure(let error):
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            return
        }
        if CommandLine.arguments.contains("--install-bridge-only") {
            store.installBridgeOnlyAndExit()
            return
        }

        NSApp.setActivationPolicy(.accessory)
        LoginItemInstaller.installForCurrentApp()
        store.start()

        let panel = FloatingPanelController(contentView: WidgetView(store: store))
        self.panel = panel
        panel.show(userInitiated: CommandLine.arguments.contains("--show"))
    }

    private func uninstallAndExit() -> Never {
        let bundleID = Bundle.main.bundleIdentifier ?? "local.usage-monitor.widget"
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        for instance in instances {
            print("Quitting Usage Monitor process \(instance.processIdentifier)")
            instance.terminate()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while instances.contains(where: { !$0.isTerminated }), ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        guard instances.allSatisfy(\.isTerminated) else {
            print("Usage Monitor is still running. Quit it and retry uninstall.")
            exit(1)
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let installRoot = home.appendingPathComponent(".usage-monitor")
        var restoreFailed = false
        do {
            print(try ClaudeBridgeUninstaller.restoreSettings(at: home.appendingPathComponent(".claude/settings.json"),
                                                              installRoot: installRoot))
        } catch {
            print("Could not restore Claude settings: \(error.localizedDescription)")
            print("Keeping the Claude bridge and installation receipt for a retry.")
            restoreFailed = true
        }

        var failed = restoreFailed
        let plist = LoginItemInstaller.plistURL
        if unlink(plist.path) == 0 {
            print("Removed \(plist.path)")
        } else if errno != ENOENT {
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            print("Could not remove \(plist.path): \(error.localizedDescription)")
            failed = true
        }
        do {
            try ClaudeBridgeUninstaller.removeInstalledFiles(in: installRoot, keepingBridge: restoreFailed) { print($0) }
        } catch {
            print("Could not clean up \(installRoot.path): \(error.localizedDescription)")
            failed = true
        }
        UserDefaults.standard.removePersistentDomain(forName: bundleID)
        print("Removed preferences for \(bundleID)")
        if failed {
            print("Uninstall incomplete. Resolve the reported error and retry.")
            exit(1)
        }

        let app = LoginItemInstaller.currentAppBundleURL() ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        print("Uninstalled. You can now delete \(app.path).")
        exit(0)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Launch Services reuses the running process when the launcher is run again.
        panel?.show(userInitiated: true)
        store.refreshCodex()
        store.refreshClaude()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private var diagnosticReader: CodexAccountReader?

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
    }
}
