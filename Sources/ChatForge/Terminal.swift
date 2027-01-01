import AppKit
import SwiftUI

/// A terminal app that can run a `.command` script when asked to open it.
struct TerminalApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    var id: String { bundleID }

    static let terminal = TerminalApp(bundleID: "com.apple.Terminal", name: "Terminal")

    /// Terminals known to run `.command` files; only the installed ones are offered.
    static let known: [TerminalApp] = [
        terminal,
        TerminalApp(bundleID: "com.googlecode.iterm2", name: "iTerm2"),
        TerminalApp(bundleID: "com.mitchellh.ghostty", name: "Ghostty"),
        TerminalApp(bundleID: "dev.warp.Warp-Stable", name: "Warp"),
    ]

    /// UserDefaults key holding the chosen terminal's bundle ID.
    static let settingKey = "terminalBundleID"

    var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    static var installed: [TerminalApp] { known.filter { $0.appURL != nil } }

    /// The terminal chosen in Settings, or Terminal if none is chosen or it's no longer installed.
    static var preferred: TerminalApp {
        let id = UserDefaults.standard.string(forKey: settingKey)
        return installed.first { $0.bundleID == id } ?? terminal
    }

    /// Runs `command` in the preferred terminal via a throwaway .command script that deletes itself.
    /// If that fails, the command is copied to the clipboard instead.
    @MainActor
    static func open(_ command: String) {
        let app = preferred
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chatforge-\(UUID().uuidString.prefix(8)).command")
        let script = "#!/bin/zsh -l\nrm -f \(ResumeCommand.shellQuote(url.path))\n\(command)\n"
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        } catch {
            AppModel.copy(command)
            return
        }
        guard let appURL = app.appURL else { NSWorkspace.shared.open(url); return }
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard error != nil else { return }
            Task { @MainActor in
                try? FileManager.default.removeItem(at: url)
                AppModel.copy(command)
                let alert = NSAlert()
                alert.messageText = "Couldn't open \(app.name)"
                alert.informativeText = "The command was copied to the clipboard instead."
                alert.runModal()
            }
        }
    }
}

/// The Settings window (⌘,). One tab per group of settings.
struct SettingsView: View {
    var body: some View {
        TabView {
            TerminalSettings()
                .tabItem { Label("Terminal", systemImage: "terminal") }
        }
        .frame(width: 460)
    }
}

struct TerminalSettings: View {
    @AppStorage(TerminalApp.settingKey) private var terminalID = TerminalApp.terminal.bundleID

    var body: some View {
        Form {
            Picker("Open commands in", selection: $terminalID) {
                ForEach(TerminalApp.installed) { Text($0.name).tag($0.bundleID) }
            }
            Text("Used by Open in Terminal. Only installed terminals are listed.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            // A terminal that was uninstalled would leave the picker without a selection.
            if !TerminalApp.installed.contains(where: { $0.bundleID == terminalID }) {
                terminalID = TerminalApp.terminal.bundleID
            }
        }
    }
}
