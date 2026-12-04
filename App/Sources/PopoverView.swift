import SwiftUI

/// The popover content, in the Liquid Glass style (system materials, not custom colors). Scaffold:
/// server status, the address with a copy button, the CA fingerprint, a field to share text and the
/// texts shared so far. The full activity log, inbox and settings follow in the roadmap.
struct PopoverView: View {
    let server: ServerController
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if case .failed(let message) = server.state {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            if server.needsSetup {
                SetupCard(server: server)
            } else if server.isRunning {
                addressSection
                shareSection
                inboxSection
            }

            Divider()
            HStack {
                Text("shareparty").font(.caption).foregroundStyle(.secondary)
                Spacer()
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
        case .running: "On"
        case .failed: "Error"
        }
    }

    private var addressSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Open in a browser on another device")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(server.addresses, id: \.self) { address in
                HStack {
                    Text(address).font(.system(.caption, design: .monospaced)).lineLimit(1)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(address, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                }
            }
            if !server.fingerprint.isEmpty {
                Text("CA SHA-256: \(server.fingerprint)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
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

    /// The recent-shares inbox. Scrolls within a capped height so the header, addresses and share
    /// field above it always stay visible — otherwise a long list pushes the popover past the screen
    /// and the top (status and reachable URLs) gets clipped.
    @ViewBuilder private var inboxSection: some View {
        if !server.recentItems.isEmpty {
            Divider()
            HStack {
                Text("Inbox").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("Drop files on the menu bar icon to share them")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(server.recentItems.prefix(50)) { item in
                        InboxRow(item: item, server: server)
                    }
                }
            }
            .frame(maxHeight: 220)
        }
    }

    private func send() {
        server.shareText(draft)
        draft = ""
    }
}

/// One row of the popover inbox: a shared text (copy) or a shared file (reveal in Finder, drag out to
/// Finder or another app), each with withdraw (CONCEPT.md "Popover: inbox with drag-out, Reveal in
/// Finder").
private struct InboxRow: View {
    let item: ServerController.RecentItem
    let server: ServerController

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            icon
            label
            Spacer(minLength: 4)
            if !item.revoked { actions }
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
            Text(text)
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
            // Drag the file out to Finder or another app.
            .if(item.fileURL != nil) { view in
                view.onDrag { NSItemProvider(contentsOf: item.fileURL!) ?? NSItemProvider() }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        switch item.content {
        case .text(let text):
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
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
        Button(role: .destructive) {
            server.withdraw(item.id)
        } label: { Image(systemName: "arrow.uturn.backward") }
            .buttonStyle(.borderless)
            .help("Withdraw")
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
