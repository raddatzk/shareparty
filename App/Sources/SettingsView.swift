import AppKit
import ServiceManagement
import SharepartyCore
import SwiftUI

/// The Settings window (CONCEPT.md "Settings"), in tabs like in the sibling apps. Its own window, so it
/// survives the transient popover closing.
struct SettingsView: View {
    let server: ServerController

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralTab(server: server) }
            Tab("Connection", systemImage: "network") { ConnectionTab(server: server) }
            Tab("Security", systemImage: "lock") { SecurityTab(server: server) }
        }
        .frame(minWidth: 520, minHeight: 480)
    }
}

struct GeneralTab: View {
    let server: ServerController

    var body: some View {
        Form {
            LoginSettings()
            UpdateSettings()
            AutoOffSettings(server: server)
        }
        .formStyle(.grouped)
    }
}

struct ConnectionTab: View {
    let server: ServerController

    var body: some View {
        Form {
            ConnectionSettings(server: server, initialMode: server.portMode, initialFixedPort: server.fixedPort)
            InternetSettings(server: server)
        }
        .formStyle(.grouped)
    }
}

struct SecurityTab: View {
    let server: ServerController

    var body: some View {
        Form {
            PasswordSettings(server: server)
            ContentEncryptionSettings(server: server)
            CertificateSettings(server: server)
        }
        .formStyle(.grouped)
    }
}

private struct LoginSettings: View {
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var needsApproval = LaunchAtLogin.needsApproval
    @State private var error: String?

    var body: some View {
        Section {
            Toggle("Open at login", isOn: Binding(get: { launchAtLogin }, set: set))
            if needsApproval {
                LabeledContent("Allow shareparty under Login Items to finish.") {
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        // It also changes in System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func set(_ on: Bool) {
        do {
            try LaunchAtLogin.setEnabled(on)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        refresh() // the real state, also after a refusal
    }

    private func refresh() {
        launchAtLogin = LaunchAtLogin.isEnabled
        needsApproval = LaunchAtLogin.needsApproval
    }
}

/// One clock for the server and the internet path (CONCEPT.md "Automatic off").
private struct AutoOffSettings: View {
    let server: ServerController

    var body: some View {
        Section {
            Picker("Turn shareparty off", selection: Binding(get: { server.autoOffMinutes },
                                                             set: { server.setAutoOff(minutes: $0) })) {
                ForEach(AutoOff.choices, id: \.self) { choice in
                    Text(Self.label(minutes: choice)).tag(choice)
                }
            }
            if let offAt = server.offAt {
                LabeledContent("Turns off at \(offAt.formatted(date: .omitted, time: .shortened))") {
                    Button("Restart Timer") { server.resetAutoOff() }
                }
            }
        } header: {
            Text("Automatic off")
        } footer: {
            Text("Counted from turning shareparty on; a notification warns 2 minutes before. Internet access goes off with it and stays off.")
        }
    }

    static func label(minutes: Int) -> String {
        guard minutes > 0 else { return String(localized: "Never") }
        guard minutes % 60 == 0 else { return String(localized: "After \(minutes) minutes") }
        let hours = minutes / 60
        return hours == 1 ? String(localized: "After 1 hour") : String(localized: "After \(hours) hours")
    }
}

/// Self-updates through Sparkle (CONCEPT.md "Updates with Sparkle"): the daily check and a manual
/// one. Builds that can't update themselves (debug builds, no Sparkle key yet) say so.
private struct UpdateSettings: View {
    @Bindable private var updater = Updater.shared

    var body: some View {
        Section {
            Toggle("Check for updates every day", isOn: $updater.checksAutomatically)
                .disabled(!updater.isAvailable)
            LabeledContent {
                Button("Check Now") { updater.checkForUpdates() }
                    .disabled(!updater.isAvailable || !updater.canCheck)
            } label: {
                Link(destination: AppVersion.releaseURL) { Text(verbatim: "shareparty \(AppVersion.label)") }
                    .help("Open the release on GitHub")
            }
        } header: {
            Text("Updates")
        } footer: {
            if !updater.isAvailable {
                Text("This build doesn’t update itself: it is a development build.")
            } else if let last = updater.lastCheck {
                Text("Last checked \(last.formatted(date: .abbreviated, time: .shortened)). Installed with Homebrew? Updates come here too; `brew upgrade` leaves shareparty alone.")
            } else {
                Text("Installed with Homebrew? Updates come here too; `brew upgrade` leaves shareparty alone.")
            }
        }
    }
}

/// The local CA's fingerprint, to compare with what the other device's browser shows.
private struct CertificateSettings: View {
    let server: ServerController

    var body: some View {
        if !server.fingerprint.isEmpty {
            Section {
                HStack(spacing: 8) {
                    Text(server.fingerprint)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button { copyToPasteboard(server.fingerprint) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless)
                        .help("Copy")
                }
            } header: {
                Text("CA fingerprint")
            } footer: {
                Text("Compare it with the certificate the browser on the other device warns about.")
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
                    Text(server.port > 0 ? String(server.port) : String(localized: "starting…"))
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

            Text("Changing the port or inbox folder restarts the server. Existing files stay where they are and remain downloadable.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func applyPort() {
        guard let port = Int(portText) else { portError = String(localized: "Enter a number."); return }
        guard (1024...65535).contains(port) else {
            portError = String(localized: "Port must be between 1024 and 65535.")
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
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose a folder for incoming files")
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
            Text("Publishes shareparty at a public https://…ts.net address through Tailscale, for devices that can’t reach this Mac directly. Anyone who has the address reaches the login page; everything else needs the password. Turning it on starts the server if needed; it follows the automatic off in General, is off whenever shareparty quits and back on at the next start unless that time has run out.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            status
            if server.funnelEnabled, !server.contentEncryptionEnabled {
                Label("Recommended with the internet path on: also turn on content encryption under Security, so a proxy that inspects TLS (a corporate root certificate) sees only ciphertext.", systemImage: "lock.open")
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
                Button("Turn Off") { server.disableContentEncryption() }
            } else {
                SecureField("Your password, to turn it on", text: $password)
                HStack {
                    Button("Turn On", action: enable).disabled(password.isEmpty)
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
            self.error = String(localized: "That password is not correct.")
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
                Button("Change Password", action: save).disabled(!canSave)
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
            message = (String(localized: "Password changed."), true)
        } catch {
            message = (error.localizedDescription, false)
        }
    }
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
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = String(localized: "shareparty Settings")
            window.contentView = NSHostingView(rootView: SettingsView(server: server))
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("Settings")
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
