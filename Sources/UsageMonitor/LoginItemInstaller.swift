import Foundation

enum LoginItemInstaller {
    private static let label = "com.saharmor.coding-agents-monitor"
    private static let registeredKey = "loginItemRegistered"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static func installForCurrentApp(appURL: URL? = currentAppBundleURL(), plistURL: URL = Self.plistURL,
                                     defaults: UserDefaults = .standard) {
        guard let appURL else { return }

        do {
            let registered = defaults.bool(forKey: registeredKey)
            var plist: [String: Any]
            if FileManager.default.fileExists(atPath: plistURL.path) {
                let data = try Data(contentsOf: plistURL)
                guard let existing = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let arguments = existing["ProgramArguments"] as? [String],
                      arguments.count == 2, arguments[0] == "/usr/bin/open", arguments[1].hasPrefix("/") else { return }
                if arguments[1] == appURL.path {
                    // Adopt a registration written by an earlier version.
                    if !registered { defaults.set(true, forKey: registeredKey) }
                    return
                }
                plist = existing
            } else {
                guard !registered else { return }
                try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                plist = ["Label": label, "RunAtLoad": true, "KeepAlive": false]
            }

            plist["ProgramArguments"] = ["/usr/bin/open", appURL.path]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
            defaults.set(true, forKey: registeredKey)
        } catch {
            // Login launch is a convenience; the widget should still run if setup fails.
        }
    }

    static func currentAppBundleURL() -> URL? {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.bundleURL.standardizedFileURL
        }

        var url = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        while url.path != "/" {
            if url.pathExtension == "app" {
                return url
            }
            url.deleteLastPathComponent()
        }
        return nil
    }
}
