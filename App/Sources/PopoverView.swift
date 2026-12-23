import SharepartyCore
import SwiftUI

/// The menu bar popover (CONCEPT.md "Popover"): the server's switch, a field to share text, the latest
/// shares, and tiles for the internet path, the addresses and the automatic-off timer. The full
/// activity and the settings have their own windows.
struct PopoverView: View {
    let server: ServerController
    /// Opens the Settings window (owned by the status-item controller, since the popover is transient).
    var openSettings: () -> Void = {}
    /// Opens the full activity window with every share (the popover only shows the latest few).
    var openActivity: () -> Void = {}
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: MenuBarMetrics.spacing) {
            MenuBarHeader(name: "shareparty", status: server.statusText, isOn: server.isRunning) {
                Image(systemName: "square.and.arrow.up").font(.title2)
            } control: {
                if !server.needsSetup {
                    Toggle("On", isOn: Binding(get: { server.isRunning || server.state == .starting },
                                               set: { _ in server.toggle() }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }

            if server.needsSetup {
                MenuBarCard { SetupCard(server: server) }
            } else {
                problems
                if server.isRunning { shareField }
                inbox
                if server.isRunning { tiles }
            }

            MenuBarFooter(settingsLabel: String(localized: "Settings"), quitLabel: String(localized: "Quit shareparty"),
                          openSettings: openSettings) { EmptyView() }
        }
        .padding(MenuBarMetrics.padding)
        .frame(width: MenuBarMetrics.contentWidth + 2 * MenuBarMetrics.padding)
    }

    /// A server that could not start, or an internet path that is wanted but does not work.
    @ViewBuilder private var problems: some View {
        if case .failed(let message) = server.state {
            MenuBarCard {
                VStack(alignment: .leading, spacing: 6) {
                    Label("The server could not start", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                    Text("The port may already be in use. Pick another port — or let the system choose one — in Settings.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(message)
                        .font(.caption2).foregroundStyle(.tertiary)
                        .textSelection(.enabled).lineLimit(3)
                    Button("Open Settings…") { openSettings() }
                        .controlSize(.small)
                }
            }
        }
        if server.isRunning, let reason = server.funnelProblem {
            MenuBarCard {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No internet access").font(.callout)
                        Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(4).help(reason)
                            .textSelection(.enabled)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
    }

    private var shareField: some View {
        MenuBarCard {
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
    private var inbox: some View {
        let active = server.recentItems.filter { !$0.revoked }
        return MenuBarCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("Inbox").font(.caption).foregroundStyle(.secondary)
                ForEach(active.prefix(5)) { item in
                    InboxRow(item: item, server: server)
                }
                if active.isEmpty {
                    Text("Drop files on the menu bar icon to share them.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if active.count > 5 || server.recentItems.count > active.count {
                    Button("Show all…") { openActivity() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
        }
    }

    private var tiles: some View {
        HStack(spacing: 8) {
            // Offered once its exposure was confirmed in Settings (CONCEPT.md "Reachability …").
            if server.funnelConfirmed {
                MenuBarTile(title: server.funnelState == .working ? String(localized: "Connecting…") : String(localized: "Internet"),
                            symbol: "globe", active: server.funnelURL != nil) {
                    server.setFunnelEnabled(!server.funnelEnabled)
                }
                .help(server.funnelEnabled ? "Internet access is on: click to turn it off" : "Make shareparty reachable from the internet")
                .accessibilityAddTraits(server.funnelEnabled ? .isSelected : [])
            }
            addressTile
            if server.offAt != nil {
                MenuBarTile(title: String(localized: "Restart Timer"), symbol: "arrow.clockwise") { server.resetAutoOff() }
                    .help("Restart the automatic-off timer")
            }
        }
    }

    /// The reachable URLs and the CA fingerprint in a menu, so they don't crowd the popover (they are
    /// rarely needed after the first setup). A click copies.
    private var addressTile: some View {
        Menu {
            Section("Open in a browser on another device") {
                ForEach(server.addresses, id: \.self) { address in
                    Button { copyToPasteboard(address) } label: { Label(address, systemImage: "doc.on.doc") }
                }
            }
            if let url = server.funnelURL {
                Section("From anywhere (Tailscale Funnel)") {
                    Button { copyToPasteboard(url) } label: { Label(url, systemImage: "globe") }
                }
            }
            if server.contentEncryptionEnabled {
                Section { Label("Content encryption on", systemImage: "lock.fill") }
            }
            if !server.fingerprint.isEmpty {
                Divider()
                Button { copyToPasteboard(server.fingerprint) } label: {
                    Label("Copy CA fingerprint", systemImage: "checkmark.shield")
                }
            }
        } label: {
            MenuBarTileLabel(title: String(localized: "Copy Address"), symbol: "link")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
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

func copyToPasteboard(_ string: String) {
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
            self.error = String(localized: "Could not save the password: \(error.localizedDescription)")
        }
    }
}
