import AppKit
import SharepartyCore
import SwiftUI

/// The Settings window (CONCEPT.md "Settings"): launch at login, updates, the server port and inbox
/// folder, the CA fingerprint, and changing the login password. Opened from the popover; its own
/// window so it survives the transient popover closing.
struct SettingsView: View {
    let server: ServerController

    var body: some View {
        Form {
            GeneralSettings(server: server, initialEnabled: LaunchAtLogin.isEnabled)
            UpdateSettings()
            ConnectionSettings(server: server,
                               initialMode: server.portMode,
                               initialFixedPort: server.fixedPort)
            InternetSettings(server: server)
            ContentEncryptionSettings(server: server)
            PasswordSettings(server: server)
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 460)
    }
}

private struct GeneralSettings: View {
    let server: ServerController
    @State private var launchAtLogin: Bool
    @State private var error: String?

    init(server: ServerController, initialEnabled: Bool) {
        self.server = server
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
            // One clock for the server and the internet path (CONCEPT.md "Automatic off").
            Picker("Turn shareparty off", selection: Binding(get: { server.autoOffMinutes },
                                                             set: { server.setAutoOff(minutes: $0) })) {
                ForEach(AutoOff.choices, id: \.self) { choice in
                    Text(AutoOff.label(minutes: choice)).tag(choice)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(autoOffNote)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if server.offAt != nil {
                    Spacer()
                    Button("Reset timer") { server.resetAutoOff() }
                        .controlSize(.small)
                }
            }
        }
    }

    private var autoOffNote: String {
        let rule = "Counted from turning shareparty on; a notification warns 2 minutes before. Internet access goes off with it and stays off."
        guard let offAt = server.offAt else { return rule }
        return "Turns off at \(offAt.formatted(date: .omitted, time: .shortened)). " + rule
    }
}

/// Self-updates through Sparkle (CONCEPT.md "Updates with Sparkle"): the daily check and a manual
/// one. Builds that can't update themselves (debug builds, no Sparkle key yet) say so.
private struct UpdateSettings: View {
    @Bindable private var updater = Updater.shared

    var body: some View {
        Section("Updates") {
            Toggle("Check for updates every day", isOn: $updater.checksAutomatically)
                .disabled(!updater.isAvailable)
            LabeledContent("shareparty \(AppVersion.label)") {
                Button("Check now") { updater.checkForUpdates() }
                    .disabled(!updater.isAvailable || !updater.canCheck)
            }
            Text(LocalizedStringKey(note)) // Markdown, for the `brew upgrade` code span
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var note: String {
        guard updater.isAvailable else {
            return "This build doesn’t update itself: it is a development build."
        }
        let homebrew = "Installed with Homebrew? Updates come here too; `brew upgrade` leaves shareparty alone."
        guard let last = updater.lastCheck else { return homebrew }
        return "Last checked \(last.formatted(date: .abbreviated, time: .shortened)). " + homebrew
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

/// The opt-in internet path (CONCEPT.md "Reachability and the internet path"). Turning it on is an
/// explicit decision, so it asks for confirmation and spells out what becomes reachable.
private struct InternetSettings: View {
    let server: ServerController
    @State private var confirming = false

    var body: some View {
        Section("Internet access") {
            // The exposure is confirmed once; afterwards it is also switchable from the popover.
            Toggle("Reachable from the internet (Tailscale Funnel)", isOn: Binding(
                get: { server.funnelEnabled },
                set: { newValue in
                    if newValue, !server.funnelConfirmed { confirming = true } else { server.setFunnelEnabled(newValue) }
                }))
            Text("Publishes shareparty at a public https://…ts.net address through Tailscale, for devices that can’t reach this Mac directly. Anyone who has the address reaches the login page; everything else needs the password. Turning it on starts the server if needed; it follows the “Turn shareparty off” time above, is off whenever shareparty quits and back on at the next start unless that time has run out.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            status
            if server.funnelEnabled, !server.contentEncryptionEnabled {
                Label("Recommended with the internet path on: also turn on Content encryption below, so a proxy that inspects TLS (a corporate root certificate) sees only ciphertext.", systemImage: "lock.open")
                    .font(.caption)
                    .foregroundStyle(.tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert("Make shareparty reachable from the internet?", isPresented: $confirming) {
            Button("Turn On") { server.setFunnelEnabled(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tailscale Funnel gives this Mac a public address. Anyone on the internet who knows or finds it can open the login page and try passwords; repeated failures are slowed down, up to 5 minutes between tries per address. Tailscale’s servers relay the connection but it stays encrypted all the way to this Mac. Use a strong password.")
        }
    }

    @ViewBuilder private var status: some View {
        switch server.funnelState {
        case .off:
            EmptyView()
        case .waitingForServer:
            Label("Turns on when the server is running.", systemImage: "clock")
                .font(.caption).foregroundStyle(.secondary)
        case .working:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Talking to Tailscale…").font(.caption).foregroundStyle(.secondary)
            }
        case .on(let url):
            LabeledContent("Public address") {
                HStack(spacing: 8) {
                    Text(url)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Button {
                        copyToPasteboard(url)
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless)
                }
            }
        case .unavailable(let reason), .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Opt-in content encryption (CONCEPT.md "Content encryption"). Turning it on needs the password,
/// because the content key is wrapped under it for the browser; turning it off needs nothing.
private struct ContentEncryptionSettings: View {
    let server: ServerController
    @State private var password = ""
    @State private var error: String?

    var body: some View {
        Section("Content encryption") {
            Text("Encrypts shared text and files end to end, so a network that inspects TLS (a corporate proxy with its own certificate) sees only ciphertext. Transport only — files on this Mac stay readable. Downloads can’t resume while this is on, and an encrypted upload from Safari or Firefox is limited to 200 MB.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if server.contentEncryptionEnabled {
                LabeledContent("Status") { Text("On").foregroundStyle(.green) }
                Button("Turn off") { server.disableContentEncryption() }
            } else {
                SecureField("Your password, to turn it on", text: $password)
                HStack {
                    Button("Turn on", action: enable).disabled(password.isEmpty)
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                }
            }
        }
    }

    private func enable() {
        do {
            try server.enableContentEncryption(password: password)
            password = ""
            error = nil
        } catch {
            self.error = "That password is not correct."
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
