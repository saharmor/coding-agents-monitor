import Darwin
import Foundation

public enum ClaudeBridgeUninstaller {
    public static func restoreSettings(at settingsPath: URL, installRoot: URL) throws -> String {
        let target = try resolvedSettingsTarget(settingsPath)
        let original = try dataIfPresent(at: target)
        var settings = try readSettings(original, at: target)
        let bridgePath = installRoot.appendingPathComponent("claude-statusline-bridge.mjs").path
        guard var statusLine = settings["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String,
              let bridge = bridgePathRange(in: command, bridgePath: bridgePath) else {
            return "Left Claude settings alone because the status line does not use this bridge."
        }

        let receiptURL = installRoot.appendingPathComponent("claude-settings-install.json")
        var previousCommand: String?
        if let receipt = try dataIfPresent(at: receiptURL) {
            let metadata = try JSONSerialization.jsonObject(with: receipt) as? [String: Any]
            let previous = metadata?["previousStatusLine"] as? [String: Any]
            if let saved = previous?["command"] as? String, bridgePathRange(in: saved, bridgePath: bridgePath) == nil {
                previousCommand = saved
            }
        }

        if previousCommand == nil {
            let arguments = command[bridge.upperBound...].split(whereSeparator: \.isWhitespace)
            if let flag = arguments.lastIndex(of: "--existing-base64") {
                guard let argument = arguments.dropFirst(flag + 1).first,
                      let data = Data(base64Encoded: argument.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))),
                      let saved = String(data: data, encoding: .utf8),
                      bridgePathRange(in: saved, bridgePath: bridgePath) == nil else {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Cannot decode the previous Claude status line."])
                }
                previousCommand = saved
            }
        }

        if let previousCommand {
            statusLine["command"] = previousCommand
            settings["statusLine"] = statusLine
        } else {
            settings.removeValue(forKey: "statusLine")
        }
        try writeSettings(settings, to: target, replacing: original, during: "uninstall")
        return previousCommand == nil ? "Removed the Claude status line." : "Restored the previous Claude status line."
    }

    public static func removeInstalledFiles(in root: URL, keepingBridge: Bool, report: (String) -> Void) throws {
        let manager = FileManager.default
        let names: [String]
        do {
            names = try manager.contentsOfDirectory(atPath: root.path)
        } catch CocoaError.fileReadNoSuchFile {
            return
        }
        var files: Set<String> = ["claude-status.json", "claude-refresh-state.json"]
        if !keepingBridge {
            files.formUnion(["claude-statusline-bridge.mjs", "claude-settings-install.json"])
        }
        for name in names {
            let url = root.appendingPathComponent(name)
            if name == "claude-refresh.lock" {
                try manager.removeItem(at: url)
            } else if files.contains(name) || fnmatch(".*.tmp-*", name, 0) == 0 {
                // unlink never recursively removes a directory with a matching name.
                if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { continue }
                guard unlink(url.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            } else {
                continue
            }
            report("Removed \(url.path)")
        }
        // rmdir checks emptiness at removal time, including any files created during cleanup.
        if rmdir(root.path) == 0 {
            report("Removed \(root.path)")
        } else if errno != ENOTEMPTY && errno != ENOENT {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
