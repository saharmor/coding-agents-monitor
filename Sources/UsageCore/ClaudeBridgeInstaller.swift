import Darwin
import Foundation

public struct ClaudeBridgeInstallResult: Equatable, Sendable {
    public var changedBridge: Bool
    public var changedSettings: Bool
    public var backupPath: String?
    public var bridgePath: String
    public var metadataPath: String
}

public enum ClaudeBridgeInstallError: Error, LocalizedError, Equatable {
    case nodeUnavailable
    case claudeNotFound
    case customConfigDirectory
    case settingsChanged(during: String)
    case missingBridgeSource(String)
    case invalidSettingsJSON(String)
    case unsupportedSettingsRoot(String)

    public var errorDescription: String? {
        switch self {
        case .nodeUnavailable:
            return "Install Node.js 18+ to show Claude usage"
        case .claudeNotFound:
            return "Claude Code not found"
        case .customConfigDirectory:
            return "Custom CLAUDE_CONFIG_DIR is not supported"
        case .settingsChanged(let operation):
            return "Claude settings changed during \(operation); try again"
        case .missingBridgeSource(let path):
            return "Claude bridge source was not found at \(path)"
        case .invalidSettingsJSON(let path):
            return "Claude settings are not valid JSON: \(path)"
        case .unsupportedSettingsRoot(let path):
            return "Claude settings must be a JSON object: \(path)"
        }
    }
}

public struct ClaudeBridgeInstaller: Sendable {
    public var settingsPath: URL
    public var bridgeSourcePath: URL
    public var installRoot: URL
    public var now: @Sendable () -> Date

    public init(
        settingsPath: URL,
        bridgeSourcePath: URL,
        installRoot: URL,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.settingsPath = settingsPath
        self.bridgeSourcePath = bridgeSourcePath
        self.installRoot = installRoot
        self.now = now
    }

    public func install(force: Bool = false, node: URL? = NodeRuntime.findExecutable(),
                        configDirectory: String? = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]) throws -> ClaudeBridgeInstallResult {
        guard node != nil else { throw ClaudeBridgeInstallError.nodeUnavailable }
        let fileManager = FileManager.default
        let claudeDirectory = settingsPath.deletingLastPathComponent().standardizedFileURL
        if let configDirectory,
           URL(fileURLWithPath: (configDirectory as NSString).expandingTildeInPath).standardizedFileURL.path != claudeDirectory.path {
            throw ClaudeBridgeInstallError.customConfigDirectory
        }
        var isDirectory: ObjCBool = false
        if !force && !(fileManager.fileExists(atPath: claudeDirectory.path, isDirectory: &isDirectory) && isDirectory.boolValue) {
            throw ClaudeBridgeInstallError.claudeNotFound
        }
        guard fileManager.fileExists(atPath: bridgeSourcePath.path) else {
            throw ClaudeBridgeInstallError.missingBridgeSource(bridgeSourcePath.path)
        }

        try fileManager.createDirectory(
            at: installRoot,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let bridgeDestination = installRoot.appendingPathComponent("claude-statusline-bridge.mjs")
        let bridgeData = try Data(contentsOf: bridgeSourcePath)
        let changedBridge = try dataIfPresent(at: bridgeDestination) != bridgeData
        if changedBridge {
            try atomicWrite(data: bridgeData, to: bridgeDestination, permissions: 0o755)
        }

        let target = try resolvedSettingsTarget(settingsPath)
        let original = try dataIfPresent(at: target)
        var settings = try readSettings(original, at: target)
        let previousStatusLine = settings["statusLine"] as? [String: Any]
        let previousCommand = previousStatusLine?["command"] as? String
        let metadataURL = installRoot.appendingPathComponent("claude-settings-install.json")
        let hasReceipt = fileManager.fileExists(atPath: metadataURL.path)
        let usesBridge = bridgePathRange(in: previousCommand ?? "", bridgePath: bridgeDestination.path) != nil
        let changedSettings = !usesBridge && (force || !hasReceipt)
        var backupPath: String?
        if changedSettings {
            let bridgeCommand = makeBridgeCommand(bridgePath: bridgeDestination.path, previousCommand: previousCommand)
            var nextStatusLine = previousStatusLine ?? [:]
            nextStatusLine["type"] = "command"
            nextStatusLine["command"] = bridgeCommand
            settings["statusLine"] = nextStatusLine
            backupPath = try backupSettings(original, at: target)
            try writeSettings(settings, to: target, replacing: original, during: "install")
            try writeMetadata(
                metadataURL: metadataURL,
                bridgePath: bridgeDestination.path,
                settingsPath: target.path,
                backupPath: backupPath,
                previousStatusLine: previousStatusLine,
                installedCommand: bridgeCommand
            )
        }

        return ClaudeBridgeInstallResult(
            changedBridge: changedBridge,
            changedSettings: changedSettings,
            backupPath: backupPath,
            bridgePath: bridgeDestination.path,
            metadataPath: metadataURL.path
        )
    }

    private func backupSettings(_ original: Data?, at target: URL) throws -> String? {
        guard let original else { return nil }
        let backupName = "settings.json.backup-usage-monitor-\(backupTimestamp())-\(UUID().uuidString)"
        let backupURL = target.deletingLastPathComponent().appendingPathComponent(backupName)
        try atomicWrite(data: original, to: backupURL, permissions: 0o600)
        return backupURL.path
    }

    private func writeMetadata(
        metadataURL: URL,
        bridgePath: String,
        settingsPath: String,
        backupPath: String?,
        previousStatusLine: [String: Any]?,
        installedCommand: String
    ) throws {
        var metadata: [String: Any] = [
            "installedCommand": installedCommand,
            "installedAt": ISO8601DateFormatter().string(from: now()),
            "bridgePath": bridgePath,
            "settingsPath": settingsPath
        ]
        if let backupPath {
            metadata["backupPath"] = backupPath
        }
        if let previousStatusLine {
            metadata["previousStatusLine"] = previousStatusLine
        } else {
            metadata["previousStatusLine"] = NSNull()
        }
        let data = try JSONSerialization.data(
            withJSONObject: metadata,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try atomicWrite(data: data, to: metadataURL, permissions: 0o600)
    }

    private func makeBridgeCommand(bridgePath: String, previousCommand: String?) -> String {
        let quotedBridge = shellQuote(bridgePath)
        guard
            let previousCommand,
            !previousCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return "/usr/bin/env node \(quotedBridge)"
        }

        let encoded = Data(previousCommand.utf8).base64EncodedString()
        return "/usr/bin/env node \(quotedBridge) --existing-base64 \(shellQuote(encoded))"
    }

    private func backupTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.string(from: now())
    }
}

func bridgePathRange(in command: String, bridgePath: String) -> Range<String.Index>? {
    command.range(of: shellQuote(bridgePath)) ?? command.range(of: bridgePath)
}

private func shellQuote(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
}

func dataIfPresent(at url: URL) throws -> Data? {
    do {
        return try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
        return nil
    }
}

func resolvedSettingsTarget(_ path: URL) throws -> URL {
    var target = path.resolvingSymlinksInPath()
    // Foundation leaves a dangling settings link unresolved when its target is still new.
    for _ in 0..<MAXSYMLINKS {
        guard let link = try? FileManager.default.destinationOfSymbolicLink(atPath: target.path) else { return target }
        target = URL(fileURLWithPath: link, relativeTo: target.deletingLastPathComponent()).absoluteURL
    }
    throw POSIXError(.ELOOP)
}

func readSettings(_ original: Data?, at target: URL) throws -> [String: Any] {
    guard let original, !original.isEmpty else { return [:] }
    guard let object = try? JSONSerialization.jsonObject(with: original) else {
        throw ClaudeBridgeInstallError.invalidSettingsJSON(target.path)
    }
    guard let dictionary = object as? [String: Any] else {
        throw ClaudeBridgeInstallError.unsupportedSettingsRoot(target.path)
    }
    return dictionary
}

func writeSettings(_ settings: [String: Any], to target: URL, replacing original: Data?, during operation: String) throws {
    let data = try JSONSerialization.data(
        withJSONObject: settings,
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try atomicWrite(data: data, to: target) {
        guard try dataIfPresent(at: target) == original else { throw ClaudeBridgeInstallError.settingsChanged(during: operation) }
    }
}

private func atomicWrite(data: Data, to destination: URL, permissions: mode_t? = nil,
                         beforeRename: () throws -> Void = {}) throws {
    let mode: mode_t
    if let permissions {
        mode = permissions
    } else {
        var info = stat()
        if stat(destination.path, &info) == 0 {
            mode = info.st_mode & 0o7777
        } else if errno == ENOENT {
            mode = 0o600
        } else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    let temporary = destination.deletingLastPathComponent()
        .appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
    let fd = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { unlink(temporary.path) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    guard fchmod(fd, mode) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    try handle.close()
    try beforeRename()
    guard Darwin.rename(temporary.path, destination.path) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
