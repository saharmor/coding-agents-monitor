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
    let result = try installer.install()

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
    try #"{"statusLine":{"type":"command","command":"/usr/bin/env node '/tmp/claude-statusline-bridge.mjs'"}}"#
        .data(using: .utf8)!
        .write(to: settingsPath)
    try "console.log('bridge')\n".data(using: .utf8)!.write(to: bridgeSource)

    let installer = ClaudeBridgeInstaller(
        settingsPath: settingsPath,
        bridgeSourcePath: bridgeSource,
        installRoot: installRoot
    )
    let result = try installer.install()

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
    let result = try installer.install()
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

    #expect(throws: ClaudeBridgeInstallError.settingsChanged) { try installer.install() }
    #expect(try Data(contentsOf: settings) == edit)
    #expect(try manager.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.contains(".tmp-") })
}
