import Foundation
import Testing
@testable import UsageCore

private func withInstallation(_ settings: String, test: (ClaudeBridgeInstaller, URL) throws -> Void) throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("user's --existing-base64 files-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    let claude = root.appendingPathComponent(".claude")
    try manager.createDirectory(at: claude, withIntermediateDirectories: true)
    let target = root.appendingPathComponent("dotfile.json")
    try Data(settings.utf8).write(to: target)
    try manager.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
    let link = claude.appendingPathComponent("settings.json")
    try manager.createSymbolicLink(at: link, withDestinationURL: target)
    let source = root.appendingPathComponent("bridge.mjs")
    try Data("// bridge".utf8).write(to: source)
    let installer = ClaudeBridgeInstaller(settingsPath: link, bridgeSourcePath: source,
                                         installRoot: root.appendingPathComponent(".usage-monitor"))
    let node = root.appendingPathComponent("node")
    _ = try installer.install(node: node, configDirectory: nil)
    _ = try installer.install(node: node, configDirectory: nil)
    try test(installer, target)
}

@Test(arguments: [false, true])
func uninstallRestoresThePreviousCommandAndKeepsCurrentSettings(legacyReceipt: Bool) throws {
    try withInstallation(#"{"statusLine":{"type":"command","command":"echo 'previous'"}}"#) { installer, target in
        let data = try Data(contentsOf: target)
        var settings = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var statusLine = try #require(settings["statusLine"] as? [String: Any])
        statusLine["padding"] = 7
        settings["statusLine"] = statusLine
        settings["model"] = "opus"
        try JSONSerialization.data(withJSONObject: settings).write(to: target)
        if legacyReceipt {
            let receipt = installer.installRoot.appendingPathComponent("claude-settings-install.json")
            try JSONSerialization.data(withJSONObject: ["previousStatusLine": statusLine]).write(to: receipt)
        }

        _ = try ClaudeBridgeUninstaller.restoreSettings(at: installer.settingsPath, installRoot: installer.installRoot)
        let restored = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any])
        let line = try #require(restored["statusLine"] as? [String: Any])
        #expect(line["command"] as? String == "echo 'previous'")
        #expect(line["padding"] as? Int == 7)
        #expect(restored["model"] as? String == "opus")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: installer.settingsPath.path) == target.path)
        #expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o640)
    }
}

@Test func uninstallRemovesStatusLineWhenThereWasNoPreviousCommand() throws {
    try withInstallation(#"{"model":"opus"}"#) { installer, target in
        _ = try ClaudeBridgeUninstaller.restoreSettings(at: installer.settingsPath, installRoot: installer.installRoot)
        let restored = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: String])
        #expect(restored == ["model": "opus"])
    }
}

@Test func uninstallLeavesAnotherStatusLineByteForByteAlone() throws {
    try withInstallation("{}") { installer, target in
        let replacement = Data(#"{ "statusLine": {"command":"/another/claude-statusline-bridge.mjs"} }"#.utf8)
        try replacement.write(to: target)
        let message = try ClaudeBridgeUninstaller.restoreSettings(at: installer.settingsPath, installRoot: installer.installRoot)
        #expect(message.contains("Left Claude settings alone"))
        #expect(try Data(contentsOf: target) == replacement)
    }
}

@Test func uninstallKeepsRecoveryFilesOnRestoreFailureAndCleansOnlyKnownFiles() throws {
    try withInstallation("{}") { installer, target in
        let manager = FileManager.default
        let root = installer.installRoot
        try Data("broken json".utf8).write(to: target)
        #expect(throws: ClaudeBridgeInstallError.invalidSettingsJSON(target.resolvingSymlinksInPath().path)) {
            try ClaudeBridgeUninstaller.restoreSettings(at: installer.settingsPath, installRoot: root)
        }
        let lock = root.appendingPathComponent("claude-refresh.lock")
        try manager.createDirectory(at: lock, withIntermediateDirectories: false)
        for name in ["claude-refresh.lock/owner", "claude-status.json", "claude-refresh-state.json", ".state.tmp-123", "notes"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        try ClaudeBridgeUninstaller.removeInstalledFiles(in: root, keepingBridge: true) { _ in }
        #expect(try Set(manager.contentsOfDirectory(atPath: root.path)) == ["claude-statusline-bridge.mjs", "claude-settings-install.json", "notes"])

        try ClaudeBridgeUninstaller.removeInstalledFiles(in: root, keepingBridge: false) { _ in }
        #expect(try manager.contentsOfDirectory(atPath: root.path) == ["notes"])
        try manager.removeItem(at: root.appendingPathComponent("notes"))
        try ClaudeBridgeUninstaller.removeInstalledFiles(in: root, keepingBridge: false) { _ in }
        #expect(!manager.fileExists(atPath: root.path))
        try ClaudeBridgeUninstaller.removeInstalledFiles(in: root, keepingBridge: false) { _ in }
    }
}

@Test func newSettingsBehindADanglingLinkStayLinkedThroughUninstall() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    let link = root.appendingPathComponent("settings.json")
    try manager.createSymbolicLink(atPath: link.path, withDestinationPath: "dotfile")
    let source = root.appendingPathComponent("bridge.mjs")
    try Data("// bridge".utf8).write(to: source)
    let installer = ClaudeBridgeInstaller(settingsPath: link, bridgeSourcePath: source,
                                         installRoot: root.appendingPathComponent(".usage-monitor"))

    let result = try installer.install(node: root.appendingPathComponent("node"), configDirectory: nil)
    #expect(result.changedSettings)
    _ = try ClaudeBridgeUninstaller.restoreSettings(at: link, installRoot: installer.installRoot)
    #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == "dotfile")
    let target = try Data(contentsOf: root.appendingPathComponent("dotfile"))
    #expect(try JSONSerialization.jsonObject(with: target) as? [String: String] == [:])
}
