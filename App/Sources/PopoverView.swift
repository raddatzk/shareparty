import SharepartyCore
import SwiftUI

/// The popover content, in the Liquid Glass style (system materials, not custom colors). Scaffold:
/// server status, the address with a copy button, the CA fingerprint, a field to share text and the
/// texts shared so far. The full activity log, inbox and settings follow in the roadmap.
struct PopoverView: View {
    let server: ServerController
    /// Opens the Settings window (owned by the status-item controller, since the popover is transient).
    var openSettings: () -> Void = {}
    /// Opens the full activity window with every share (the popover only shows the latest few).
    var openActivity: () -> Void = {}
    /// Closes the popover and lets Sparkle look for an update (its own window shows the result).
    var checkForUpdates: () -> Void = {}
    private let updater = Updater.shared
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if !server.needsSetup, server.funnelConfirmed, server.isRunning || server.state == .starting {
                funnelRow
            }

            if case .failed(let message) = server.state {
                VStack(alignment: .leading, spacing: 6) {
                    Label("The server could not start", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                    Text("The port may already be in use. Pick another port — or let the system choose one — in Settings.")
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(message)
                        .font(.caption2).foregroundStyle(.tertiary)
                        .textSelection(.enabled).lineLimit(3)
                    Button("Open Settings…") { openSettings() }
                        .controlSize(.small)
                }
            }

            if server.needsSetup {
                SetupCard(server: server)
            } else {
                // Address and sharing only make sense with the server up; what was already shared
                // stays visible (copy, reveal, drag out, delete) while it is off.
                if server.isRunning {
                    connectionBar
                    shareSection
                }
                inboxSection
            }

            Divider()
            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    Text("shareparty")
                    Link(AppVersion.label, destination: AppVersion.releaseURL)
                        .help("Open the release on GitHub")
                    // Only in builds that update themselves (a release with a Sparkle key).
                    if updater.isAvailable {
                        Button {
                            checkForUpdates()
                        } label: { Image(systemName: "arrow.down.circle") }
                            .buttonStyle(.borderless)
                            .disabled(!updater.canCheck)
                            .help("Check for updates…")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button("Settings…") { openSettings() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private var header: some View {
        HStack {
            Label("shareparty", systemImage: "square.and.arrow.up")
                .font(.headline)
            Spacer()
            if server.isRunning, server.offAt != nil {
                Button {
                    server.resetAutoOff()
                } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Reset the timer: turn off \(AutoOff.label(minutes: server.autoOffMinutes).lowercased()) from now")
            }
            if !server.needsSetup {
                Toggle(isOn: Binding(get: { server.isRunning || server.state == .starting },
                                     set: { _ in server.toggle() })) {
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
    }

    private var statusText: String {
        switch server.state {
        case .stopped: "Off"
        case .starting: "Starting…"
        case .running: server.offAt.map { "On until \(clockTime($0))" } ?? "On"
        case .failed: "Error"
        }
    }

    /// Quick switch for the internet path, offered once its exposure was confirmed in Settings and
    /// only while the server is on (the switch speaks for itself, so "off" gets no detail line). It
    /// follows the single automatic-off time shown in the header.
    private var funnelRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "globe")
                .foregroundStyle(server.funnelURL != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text("Internet access").font(.caption)
                if server.funnelState != .off {
                    funnelDetail.font(.caption2).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if let url = server.funnelURL {
                Button {
                    copyToPasteboard(url)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy \(url)")
            }
            Toggle("Internet access", isOn: Binding(get: { server.funnelEnabled },
                                                    set: { server.setFunnelEnabled($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }

    @ViewBuilder private var funnelDetail: some View {
        switch server.funnelState {
        case .off:
            EmptyView()
        case .waitingForServer:
            Text("Waiting for the server…").foregroundStyle(.secondary)
        case .working:
            Text("Talking to Tailscale…").foregroundStyle(.secondary)
        case .on:
            // The time is shareparty's single automatic-off time, shown once in the header.
            Text("Public").foregroundStyle(.secondary)
        case .unavailable(let reason), .failed(let reason):
            Text(reason).foregroundStyle(.orange).help(reason)
        }
    }

    private func clockTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// The reachable URLs and the CA fingerprint, tucked into a submenu so they don't crowd the main
    /// popover (they are rarely needed after the first setup). Each address copies on click; the CA
    /// fingerprint can be copied too, and the full value is also shown in Settings.
    private var connectionBar: some View {
        Menu {
            Section("Open in a browser on another device") {
                ForEach(server.addresses, id: \.self) { address in
                    Button {
                        copyToPasteboard(address)
                    } label: {
                        Label(address, systemImage: "doc.on.doc")
                    }
                }
            }
            if server.contentEncryptionEnabled {
                Section {
                    Label("Content encryption on", systemImage: "lock.fill")
                }
            }
            if let url = server.funnelURL {
                Section("From anywhere (Tailscale Funnel)") {
                    Button {
                        copyToPasteboard(url)
                    } label: {
                        Label(url, systemImage: "globe")
                    }
                }
            }
            if !server.fingerprint.isEmpty {
                Divider()
                Button {
                    copyToPasteboard(server.fingerprint)
                } label: {
                    Label("Copy CA fingerprint", systemImage: "checkmark.shield")
                }
            }
        } label: {
            // The globe marks that shareparty is reachable from the internet right now.
            Label("Connection", systemImage: server.funnelURL == nil ? "network" : "globe")
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
    }

    private var shareSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("Share text").font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Text for the other devices", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
                Button("Share", action: send)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    /// The recent-shares inbox: only the latest few active shares, to keep the menu bar compact. The
    /// full history (including withdrawn items) lives in the activity window behind "Show all…".
    @ViewBuilder private var inboxSection: some View {
        let active = server.recentItems.filter { !$0.revoked }
        if !active.isEmpty {
            Divider()
            HStack {
                Text("Inbox").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("Drop files on the menu bar icon to share them")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(active.prefix(5)) { item in
                    InboxRow(item: item, server: server)
                }
            }
            if active.count > 5 || server.recentItems.count > active.count {
                Button("Show all…") { openActivity() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
    }

    private func send() {
        server.shareText(draft)
        draft = ""
    }
}

/// One row of the inbox / activity list: a shared text (copy) or a shared file (reveal in Finder, drag
/// out to Finder or another app). Every row offers Delete (hard-delete); copy/reveal are offered only
/// while the share is still active. Shared by the popover and the activity window.
struct InboxRow: View {
    let item: ServerController.RecentItem
    let server: ServerController

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            icon
            label
            Spacer(minLength: 4)
            actions
        }
        .padding(.vertical, 2)
    }

    private var icon: some View {
        Image(systemName: item.isFile ? "doc" : "text.alignleft")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(width: 14)
    }

    @ViewBuilder private var label: some View {
        switch item.content {
        case .text(let text):
            // Links are clickable (http, https, www.); they open in the default browser.
            Text(Self.linked(text, active: !item.revoked))
                .font(.caption)
                .lineLimit(2)
                .strikethrough(item.revoked)
                .foregroundStyle(item.revoked ? .secondary : .primary)
        case .file(let name, let size, _):
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(item.revoked)
                    .foregroundStyle(item.revoked ? .secondary : .primary)
                if let size {
                    Text(byteCount(size)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            // Drag the file out to Finder or another app. Offered as a plain file URL (like a drag from
            // Finder), not via `NSItemProvider(contentsOf:)`: that one becomes a file promise, which
            // apps on the Java runtime (IntelliJ) and many others can't accept as a drop.
            .if(item.fileURL != nil) { view in
                view.onDrag { NSItemProvider(object: item.fileURL! as NSURL) }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if !item.revoked {
            switch item.content {
            case .text(let text):
                Button {
                    copyToPasteboard(text)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy")
            case .file:
                if let url = item.fileURL {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.borderless)
                        .help("Reveal in Finder")
                }
            }
        }
        Button(role: .destructive) {
            server.delete(item.id)
        } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless)
            .help("Delete")
    }

    /// The text with its web links (LinkDetector) as tappable, underlined links. A withdrawn
    /// share keeps plain text.
    static func linked(_ text: String, active: Bool) -> AttributedString {
        var result = AttributedString(text)
        guard active else { return result }
        for link in LinkDetector.links(in: text) {
            guard let lower = AttributedString.Index(link.range.lowerBound, within: result),
                  let upper = AttributedString.Index(link.range.upperBound, within: result)
            else { continue }
            result[lower..<upper].link = link.url
            result[lower..<upper].underlineStyle = .single
        }
        return result
    }

    private func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private extension View {
    /// Applies `transform` only when `condition` holds (used to attach `.onDrag` to file rows only).
    @ViewBuilder func `if`<T: View>(_ condition: Bool, transform: (Self) -> T) -> some View {
        if condition { transform(self) } else { self }
    }
}

private func copyToPasteboard(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}

/// First-run card (CONCEPT.md "Login and session"): the Mac owner sets the one password that remote
/// browsers log in with. Nothing is served until it is set.
private struct SetupCard: View {
    let server: ServerController
    @State private var password = ""
    @State private var confirm = ""
    @State private var error: String?

    private var canSave: Bool {
        password.count >= 8 && password == confirm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Set a password")
                .font(.subheadline).fontWeight(.semibold)
            Text("Other devices enter this password in the browser to connect. Keep it only on devices you trust.")
                .font(.caption).foregroundStyle(.secondary)
            SecureField("Password (at least 8 characters)", text: $password)
                .textFieldStyle(.roundedBorder)
            SecureField("Repeat password", text: $confirm)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Button("Save and start", action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
    }

    private func save() {
        guard canSave else { return }
        do {
            try server.completeSetup(password: password)
            password = ""
            confirm = ""
            error = nil
        } catch {
            self.error = "Could not save the password: \(error.localizedDescription)"
        }
    }
}
