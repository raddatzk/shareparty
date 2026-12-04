import AppKit
import SwiftUI

/// The Settings window (CONCEPT.md "Settings"): launch at login, the server port and inbox folder,
/// the CA fingerprint, and changing the login password. Opened from the popover; its own window so it
/// survives the transient popover closing.
struct SettingsView: View {
    let server: ServerController

    var body: some View {
        Form {
            GeneralSettings(initialEnabled: LaunchAtLogin.isEnabled)
            ConnectionSettings(server: server,
                               initialMode: server.portMode,
                               initialFixedPort: server.fixedPort)
            PasswordSettings(server: server)
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 460)
    }
}

private struct GeneralSettings: View {
    @State private var launchAtLogin: Bool
    @State private var error: String?

    init(initialEnabled: Bool) {
        _launchAtLogin = State(initialValue: initialEnabled)
    }

    var body: some View {
        Section("General") {
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, newValue in
                    do {
                        try LaunchAtLogin.setEnabled(newValue)
                        error = nil
                    } catch {
                        self.error = error.localizedDescription
                        launchAtLogin = LaunchAtLogin.isEnabled // revert to the real state
                    }
                }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }
}

private struct ConnectionSettings: View {
    let server: ServerController
    @State private var portMode: ServerController.PortMode
    @State private var portText: String
    @State private var portError: String?

    init(server: ServerController, initialMode: ServerController.PortMode, initialFixedPort: Int) {
        self.server = server
        _portMode = State(initialValue: initialMode)
        _portText = State(initialValue: String(initialFixedPort))
    }

    var body: some View {
        Section("Connection") {
            Picker("Port", selection: $portMode) {
                Text("Fixed").tag(ServerController.PortMode.fixed)
                Text("Automatic (chosen at start)").tag(ServerController.PortMode.automatic)
            }
            .onChange(of: portMode) { _, newValue in
                switch newValue {
                case .automatic: server.setAutomaticPort()
                case .fixed: server.setFixedPort(Int(portText) ?? server.fixedPort)
                }
            }

            if portMode == .fixed {
                LabeledContent("Port number") {
                    HStack(spacing: 8) {
                        TextField("Port", text: $portText)
                            .labelsHidden()
                            .frame(width: 90)
                        Button("Apply", action: applyPort)
                    }
                }
                if let portError {
                    Text(portError).font(.caption).foregroundStyle(.red)
                }
            } else {
                LabeledContent("Current port") {
                    Text(server.port > 0 ? String(server.port) : "starting…")
                        .font(.system(.body, design: .monospaced))
                }
                Text("The system picks a free port each start, so the URL changes between launches.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            LabeledContent("Inbox folder") {
                HStack(spacing: 8) {
                    Text(server.inboxPath)
                        .font(.system(.caption, design: .monospaced))
                        .truncationMode(.middle)
                        .lineLimit(1)
                    Button("Change…", action: chooseFolder)
                }
            }

            if !server.fingerprint.isEmpty {
                LabeledContent("CA fingerprint") {
                    HStack(spacing: 8) {
                        Text(server.fingerprint)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(3)
                        Button {
                            copyToPasteboard(server.fingerprint)
                        } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless)
                    }
                }
            }

            Text("Changing the port or inbox folder restarts the server. Existing files stay where they are and remain downloadable.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func applyPort() {
        guard let port = Int(portText) else { portError = "Enter a number."; return }
        guard (1024...65535).contains(port) else {
            portError = "Port must be between 1024 and 65535."
            return
        }
        portError = nil
        server.setFixedPort(port)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder for incoming files"
        if panel.runModal() == .OK, let url = panel.url {
            server.changeInboxDirectory(url)
        }
    }
}

private struct PasswordSettings: View {
    let server: ServerController
    @State private var current = ""
    @State private var newPassword = ""
    @State private var confirm = ""
    @State private var message: (text: String, ok: Bool)?

    private var canSave: Bool {
        !current.isEmpty && newPassword.count >= 8 && newPassword == confirm
    }

    var body: some View {
        Section("Password") {
            SecureField("Current password", text: $current)
            SecureField("New password (at least 8 characters)", text: $newPassword)
            SecureField("Repeat new password", text: $confirm)
            HStack {
                Button("Change password", action: save).disabled(!canSave)
                if let message {
                    Text(message.text)
                        .font(.caption)
                        .foregroundStyle(message.ok ? Color.green : Color.red)
                }
            }
        }
    }

    private func save() {
        do {
            try server.changePassword(current: current, new: newPassword)
            current = ""; newPassword = ""; confirm = ""
            message = ("Password changed.", true)
        } catch {
            message = (error.localizedDescription, false)
        }
    }
}

private func copyToPasteboard(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}

/// Owns the single Settings window and brings it to the front. The app is an accessory (no Dock icon),
/// so it activates itself before showing the window; the window is kept (not released) so its state
/// survives being closed and reopened.
@MainActor
final class SettingsWindowController {
    private let server: ServerController
    private var window: NSWindow?

    init(server: ServerController) { self.server = server }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(server: server))
            let window = NSWindow(contentViewController: hosting)
            window.title = "shareparty Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
