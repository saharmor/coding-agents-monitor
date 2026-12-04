import Foundation
import Testing
@testable import UsageCore

@Test func installerBacksUpSettingsAndWrapsExistingStatusLine() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("usage-monitor-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    let claudeDir = root.appendingPathComponent(".claude")
    let installRoot = root.appendingPathComponent(".usage-monitor")
    try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: installRoot, withIntermediateDirectories: true)

    let settingsPath = claudeDir.appendingPathComponent("settings.json")
    let bridgeSource = root.appendingPathComponent("bridge.mjs")
    try #"{"statusLine":{"type":"command","command":"echo old"},"model":"opus"}"#
        .data(using: .utf8)!
        .write(to: settingsPath)
    try "console.log('bridge')\n".data(using: .utf8)!.write(to: bridgeSource)

    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: settingsPath.path)
    let installer = ClaudeBridgeInstaller(
        settingsPath: settingsPath,
        bridgeSourcePath: bridgeSource,
        installRoot: installRoot,
        now: { Date(timeIntervalSince1970: 1_782_564_969) }
    )
    let result = try installer.install(node: root.appendingPathComponent("node"), configDirectory: nil)

    #expect(result.changedSettings)
    #expect(try FileManager.default.attributesOfItem(atPath: settingsPath.path)[.posixPermissions] as? Int == 0o640)
    #expect(result.backupPath != nil)
    #expect(FileManager.default.fileExists(atPath: result.bridgePath))
    #expect(FileManager.default.fileExists(atPath: result.metadataPath))

    let data = try Data(contentsOf: settingsPath)
    let settings = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let statusLine = try #require(settings["statusLine"] as? [String: Any])
    let command = try #require(statusLine["command"] as? String)
    #expect(command.contains("claude-statusline-bridge.mjs"))
    #expect(command.contains("--existing-base64"))
    #expect(settings["model"] as? String == "opus")
}

@Test func installerIsIdempotentWhenBridgeAlreadyConfigured() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("usage-monitor-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    let claudeDir = root.appendingPathComponent(".claude")
    let installRoot = root.appendingPathComponent(".usage-monitor")
    try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: installRoot, withIntermediateDirectories: true)

    let settingsPath = claudeDir.appendingPathComponent("settings.json")
    let bridgeSource = root.appendingPathComponent("bridge.mjs")
    let bridge = installRoot.appendingPathComponent("claude-statusline-bridge.mjs")
    try #"{"statusLine":{"type":"command","command":"/usr/bin/env node '\#(bridge.path)'"}}"#
        .data(using: .utf8)!
        .write(to: settingsPath)
    try "console.log('bridge')\n".data(using: .utf8)!.write(to: bridgeSource)

    let installer = ClaudeBridgeInstaller(
        settingsPath: settingsPath,
        bridgeSourcePath: bridgeSource,
        installRoot: installRoot
    )
    let result = try installer.install(node: root.appendingPathComponent("node"), configDirectory: nil)

    #expect(!result.changedSettings)
    #expect(result.backupPath == nil)
}

@Test func installerFollowsSettingsSymlinkAndBacksUpOriginalBytesPrivately() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let claude = root.appendingPathComponent(".claude")
    let dotfiles = root.appendingPathComponent("dotfiles")
    try manager.createDirectory(at: claude, withIntermediateDirectories: true)
    try manager.createDirectory(at: dotfiles, withIntermediateDirectories: true)
    let settings = claude.appendingPathComponent("settings.json")
    let target = dotfiles.appendingPathComponent("claude.json")
    let original = Data("{ \"model\" : \"opus\" }\n".utf8)
    try original.write(to: target)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    try manager.createSymbolicLink(at: settings, withDestinationURL: target)
    let source = root.appendingPathComponent("bridge.mjs")
    try Data("// bridge".utf8).write(to: source)

    let installer = ClaudeBridgeInstaller(settingsPath: settings, bridgeSourcePath: source,
                                         installRoot: root.appendingPathComponent(".usage-monitor"))
    let result = try installer.install(node: root.appendingPathComponent("node"), configDirectory: nil)
    #expect(try manager.destinationOfSymbolicLink(atPath: settings.path) == target.path)
    #expect(try manager.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o600)
    let installed = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any])
    let statusLine = try #require(installed["statusLine"] as? [String: Any])
    #expect(statusLine["command"] as? String == "/usr/bin/env node '\(result.bridgePath)'")
    let backup = URL(fileURLWithPath: try #require(result.backupPath))
    #expect(backup.deletingLastPathComponent().resolvingSymlinksInPath().path == dotfiles.resolvingSymlinksInPath().path)
    let attributes = try manager.attributesOfItem(atPath: backup.path)
    #expect(attributes[.type] as? FileAttributeType == .typeRegular)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    #expect(try Data(contentsOf: backup) == original)
    #expect(try manager.attributesOfItem(atPath: result.bridgePath)[.posixPermissions] as? Int == 0o755)
}

@Test func installerKeepsAnEditMadeWhileBackingUpSettings() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    let settings = root.appendingPathComponent("settings.json")
    let source = root.appendingPathComponent("bridge.mjs")
    try Data("{}".utf8).write(to: settings)
    try Data("// bridge".utf8).write(to: source)
    let edit = Data(#"{"model":"changed"}"#.utf8)
    let installer = ClaudeBridgeInstaller(settingsPath: settings, bridgeSourcePath: source,
                                         installRoot: root.appendingPathComponent(".usage-monitor"), now: {
        try? edit.write(to: settings)
        return Date()
    })

    #expect(throws: ClaudeBridgeInstallError.settingsChanged(during: "install")) { try installer.install(node: root.appendingPathComponent("node"), configDirectory: nil) }
    #expect(try Data(contentsOf: settings) == edit)
    #expect(try manager.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.contains(".tmp-") })
}

@Test func relaunchPreservesTheReceiptAndForceWrapsTheReplacementCommand() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let claude = root.appendingPathComponent(".claude")
    try manager.createDirectory(at: claude, withIntermediateDirectories: true)
    let settings = claude.appendingPathComponent("settings.json")
    let source = root.appendingPathComponent("bridge.mjs")
    let node = root.appendingPathComponent("node")
    try Data(#"{"statusLine":{"type":"command","command":"echo first"}}"#.utf8).write(to: settings)
    try Data("// bridge".utf8).write(to: source)
    let installer = ClaudeBridgeInstaller(settingsPath: settings, bridgeSourcePath: source,
                                         installRoot: root.appendingPathComponent(".usage-monitor"))
    let first = try installer.install(node: node, configDirectory: nil)
    let receiptURL = URL(fileURLWithPath: first.metadataPath)
    let receiptData = try Data(contentsOf: receiptURL)
    let receipt = try #require(JSONSerialization.jsonObject(with: receiptData) as? [String: Any])
    let previous = try #require(receipt["previousStatusLine"] as? [String: String])
    #expect(previous["command"] == "echo first")
    #expect(receipt["backupPath"] as? String == first.backupPath)
    #expect(receipt["installedAt"] as? String != nil)
    let installed = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
    let statusLine = try #require(installed["statusLine"] as? [String: String])
    #expect(receipt["installedCommand"] as? String == statusLine["command"])
    #expect(try manager.attributesOfItem(atPath: first.metadataPath)[.posixPermissions] as? Int == 0o600)

    let second = try installer.install(node: node, configDirectory: nil)
    #expect(!second.changedSettings && !second.changedBridge)
    #expect(second.backupPath == nil)
    #expect(try Data(contentsOf: receiptURL) == receiptData)

    let replacement = Data(#"{ "statusLine": {"type":"command","command":"echo second"} }"#.utf8)
    try replacement.write(to: settings)
    let launch = try installer.install(node: node, configDirectory: nil)
    #expect(!launch.changedSettings)
    #expect(try Data(contentsOf: settings) == replacement)
    #expect(try Data(contentsOf: receiptURL) == receiptData)

    let forced = try installer.install(force: true, node: node, configDirectory: nil)
    #expect(forced.changedSettings)
    let encoded = Data("echo second".utf8).base64EncodedString()
    let reinstalled = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
    let newStatusLine = try #require(reinstalled["statusLine"] as? [String: String])
    #expect(newStatusLine["command"] == "/usr/bin/env node '\(first.bridgePath)' --existing-base64 '\(encoded)'")
    let newReceipt = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
    #expect((newReceipt["previousStatusLine"] as? [String: String])?["command"] == "echo second")
    #expect(try Data(contentsOf: URL(fileURLWithPath: #require(forced.backupPath))) == replacement)
}

@Test func setupChecksNodeAndClaudeDirectoryBeforeWritingFiles() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    let claude = root.appendingPathComponent(".claude")
    let settings = claude.appendingPathComponent("settings.json")
    let source = root.appendingPathComponent("bridge.mjs")
    let node = root.appendingPathComponent("node")
    try Data("// bridge".utf8).write(to: source)
    let installer = ClaudeBridgeInstaller(settingsPath: settings, bridgeSourcePath: source,
                                         installRoot: root.appendingPathComponent(".usage-monitor"))
    for force in [false, true] {
        #expect(throws: ClaudeBridgeInstallError.nodeUnavailable) {
            try installer.install(force: force, node: nil, configDirectory: nil)
        }
        #expect(throws: ClaudeBridgeInstallError.customConfigDirectory) {
            try installer.install(force: force, node: node, configDirectory: root.appendingPathComponent("custom").path)
        }
    }
    #expect(throws: ClaudeBridgeInstallError.claudeNotFound) {
        try installer.install(node: node, configDirectory: nil)
    }
    #expect(!manager.fileExists(atPath: claude.path))
    #expect(!manager.fileExists(atPath: installer.installRoot.path))

    let result = try installer.install(force: true, node: node, configDirectory: claude.path)
    #expect(result.changedSettings)
    #expect(try manager.attributesOfItem(atPath: settings.path)[.posixPermissions] as? Int == 0o600)
}
