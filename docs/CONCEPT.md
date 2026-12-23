# shareparty – Concept & Vision

4 Dec 2026 · Kevin Raddatz

## Vision & goal

shareparty is a small menu bar app for macOS 27. It turns the Mac into a hub for exchanging files and text: other devices only need a browser, and nothing gets installed on them.

**Problem:** There is no simple way to move files and text between the Mac and a locked-down Windows laptop. Nothing may be installed on Windows, but a browser is always there.

**Idea:** The Mac hosts a small HTTPS server with a web UI. Every share goes through the Mac, and every action lands in an activity log: what was shared, by whom, who picked it up, and when.

### Principles

- A browser is enough on the guest; installs or certificate imports are optional.
- The Mac stays the single source: any content can be withdrawn at any time.
- Native Mac UX in the Liquid Glass style, sharing by drag and drop onto the menu bar icon.
- Built primarily for personal use: one user, one Mac, a few devices on the same network.

### Non-goals (for now)

- No access from the internet, no cloud, no relay server. **Revised after the spike (4 Dec 2026):** on a corporate laptop with a forced full-tunnel VPN (GlobalProtect/Prisma Access) the local network is unreachable, so the LAN-only path cannot serve that device at all. An opt-in internet path stays out of the default, but is offered as a fallback — see "Setup and reachability" and "Reachability and the internet path".
- No folder sync, no replacement for Dropbox or OneDrive.
- No multi-user management and no permission model beyond "signed in or not".
- No App Store distribution: the app ships through a personal Homebrew tap and runs without a sandbox. Only the Share Extension is sandboxed.

## Use cases

shareparty has three ways to share. All three end up as an entry in the activity log and can be withdrawn there.

| Flow | Starts on | How | Result |
| --- | --- | --- | --- |
| Offer a file from the Mac | Mac | Drop onto the menu bar icon, or the Share menu | The Mac stores only a reference (bookmark), no copy. Other devices download the file in the browser. |
| Upload a file to the Mac | Other device | Drop zone or file picker in the browser | The file lands in the inbox folder on the Mac and shows up in the menu bar popover. |
| Share text | Mac or other device | Text field in the popover or the browser; on the Mac also from the clipboard | The text appears in the log; one click copies it to the clipboard. |

### Activity log

The log is the central view and looks the same in the browser and the popover. Each row shows content · uploader · downloader · timestamp.

- **Content:** file name with size and type, or the first lines of a text.
- **Uploader:** device name (e.g. "MacBook", "HP laptop") and IP.
- **Downloader:** every download or copy as its own entry, with device and time.
- **Timestamp:** when it was shared and when it was last picked up.

**Delete (revised v0.3):** Any entry can be *deleted* at any time — from the popover and the activity window on the Mac, and from the browser (`DELETE /api/shares/{id}`). The stored file (uploads only; a file reference never deletes the original) and the log record are removed completely, leaving no greyed-out trace; a download link then returns `404`. This replaces the original *withdraw* (greyed out in the history, `410 Gone`) on both surfaces and is a deliberate exception to "every action lands in the activity log": a single user favours a clean list over an audit trail. Entries withdrawn before this change still show greyed out (and still answer `410`) and can be deleted.

**Picking up on the Mac:** Uploaded files appear in the popover and can be dragged out, revealed in Finder or opened from there. A click copies text to the clipboard, just like in the browser. The popover shows only the latest few active shares; "Show all…" opens a separate activity window with the full history (withdrawn entries included).

## UX

On the Mac, shareparty lives only in the menu bar. Other devices see a single web page. Both surfaces show the same activity log.

### Menu bar icon

- **Drop a file:** The icon accepts files by drag and drop. Technically, the button of an `NSStatusItem` is an `NSView` that accepts drops via `registerForDraggedTypes([.fileURL])` (Dropover and Yoink do the same). SwiftUI's `MenuBarExtra` gives no access to it, so the status item is AppKit.
- **Feedback:** The icon highlights while a file hovers over it. After the drop a checkmark appears briefly, and the link can be put on the clipboard (optional).
- **Badge:** A dot on the icon marks new uploads or text that haven't been looked at yet.
- **Status:** When the server is stopped, the icon is greyed out.

### Popover (Liquid Glass)

Clicking the icon opens an `NSPopover` with SwiftUI content in the Liquid Glass style (`glassEffect`, `GlassEffectContainer`, system materials instead of custom colors).

*Revised (23 Dec 2026):* the popover has the same structure as in the sibling apps tapboard, pilcrow and sshvault. `MenuBarParts.swift` (header, card, tile, footer) is shared with them as a copy and knows nothing about shareparty.

- **Header:** Name, status ("On until 15:30 · public") and the server switch. Before the first password it says so and the setup card takes the place of everything below.
- **Problems:** A card only when the server could not start, or when internet access is wanted but Tailscale refuses.
- **Text:** A field to share text, while the server runs.
- **Inbox:** The latest active shares, draggable out of the popover, with copy, "Reveal in Finder" and Delete; "Show all…" opens the activity window. It stays visible while the server is off (the store is opened at launch, independent of the server), so what was already shared can still be copied, revealed, dragged out or deleted.
- **Tiles**, while the server runs: *Internet* (the quick switch, once confirmed in Settings), *Copy Address* (a menu with every address, the public URL and the CA fingerprint) and *Restart Timer* (automatic off).
- **Footer:** Settings and Quit.
- **Right click** on the icon: a plain menu with the status, On, Internet access, Restart Timer, all shares, Settings, the version, "Check for Updates…" and Quit.
- **Settings:** A window with the tabs *General* (open at login, updates, automatic off), *Connection* (port, inbox folder, internet access) and *Security* (password, content encryption, CA fingerprint). The version there links to its GitHub release (`AppVersion`; a dev build shows "dev" and links to the release list).

### Languages

English and German (since 23 Dec 2026); English is the source and the fallback. Code, logs, docs and the server's API messages stay English.

- **On the Mac** the app and the Share Extension follow the system language. The texts are in `App/Localizable.xcstrings`; `make strings` takes new ones from the code and fails if a translation is missing. `SharepartyCore` texts (Tailscale messages) are looked up in the app's catalog, too.
- **In the browser** the page follows the browser's preferred languages (`navigator.languages`, the first supported one wins), independent of the Mac: the other device may belong to someone else. The texts are in `App/Resources/Web/i18n.js`; `index.html` names a key per element, `app.js` calls `t(key)`. The choice is made in the page, without a server round trip or a setting. `WebTranslationTests` checks that every language has every text with the same placeholders and that the page uses only known ones.

### Sharing from other apps

1. **Share Extension (v0.2):** A "shareparty" entry in the Share menu of Finder and other apps. The extension is its own sandboxed target, signed with the developer account. It passes the file URL to the app through an App Group, and the app creates the reference from it. There is no Finder service as an interim step.
2. **URL scheme:** `shareparty://share?path=…` as a back door for Shortcuts and scripts.

### Web UI

A single page, optimized for Edge and Chrome on Windows:

- At the top, a drop zone for files and a text field with a "Share" button.
- Below it, the activity log as a feed, newest first, updated live.
- A download button per file, a copy button per text, "Delete" per entry.
- **Links in shared text** are clickable, in the web UI (new tab, `rel="noopener noreferrer"`) and in the popover/activity window (default browser). Deliberately narrow so nothing surprising turns into a link: only `http://`, `https://` and `www.` (opened as `https://`), never bare domains, mail addresses or other schemes (`javascript:`, `file:`); trailing sentence punctuation and unbalanced closing brackets are left out. The same rules live twice: `LinkDetector` (SharepartyCore, tested) and `appendLinkified` in `app.js`. A withdrawn text stays plain.
- On first login the browser picks a device name, which then appears in the log.
- The look follows Liquid Glass (`backdrop-filter`, rounded surfaces) and the system's light/dark mode.

### Setup and reachability

The spike showed that the hardest part is not the app but whether the two devices can reach each other at all. So the setup walks the user through that check instead of assuming the LAN works:

1. **Start the server and show the addresses.** The popover lists every address the Mac is reachable on (`https://<name>.local:<port>` and each LAN IP), with a QR code.
2. **Test from the other device.** The user opens one of those addresses in the browser on the other device. A short, content-free reachability check (just "you reached the Mac", no shares involved) confirms the path, and the activity shows the hit.
3. **If the LAN path fails, offer the internet path.** When the other device cannot reach the Mac on the LAN — typical behind a forced corporate VPN with no local-network access — the app suggests the optional internet path (see below) and walks through enabling it, then asks the user to test the public URL on the other device the same way.

This turns the biggest risk into a guided, early check: the user finds out in the first minute whether the LAN works, and gets a concrete fallback if it does not, rather than a dead end.

> **Port (revised v0.2):** the server binds `8443` by default (a stable, bookmarkable URL on the other device). If that port is already in use the server fails to start; the status item then shows an error glyph and the popover points to Settings. In Settings the port can be set to any fixed value (persisted and reused on later launches), or switched to **automatic**, where the server binds port 0 and the kernel picks a free port at each start — the real port is read back from the server once it has bound and the shown URL updates to match (the URL then changes between launches). An earlier iteration always drew a random IANA-dynamic port to avoid clashing with the spike (also on `8443`); that is now a deliberate opt-in (automatic mode) rather than the default, since the error-and-Settings flow handles a clash.

### Reachability and the internet path

For devices that cannot be reached on the LAN, shareparty offers an **opt-in internet path** built on [Tailscale Funnel](https://tailscale.com/kb/1223/funnel). It is off by default and never required for LAN use.

Why Tailscale Funnel rather than a custom relay (spike result, 4 Dec 2026):

- **It just works through the corporate tunnel.** From the test laptop, Edge reached the funnel URL through GlobalProtect; `*.ts.net` was not blocked, and outbound HTTPS is not tunneled away like the local subnet is.
- **A valid, trusted certificate.** Tailscale terminates TLS with a public Let's Encrypt certificate for `<host>.<tailnet>.ts.net`, so the whole CA-import problem on Windows disappears, and the browser is in a secure context — the clipboard API works, not just the fallback.
- **TLS ends on the Mac, not at a third party.** Tailscale's ingress relays the still-encrypted connection; `tailscaled` on the Mac terminates TLS and proxies to the local server. (Note: this still routes through Tailscale's ingress — acceptable for personal use, to be stated plainly to the user.)
- **No code to host or maintain.** A custom relay would mean hosting, an outbound connection from the Mac, and end-to-end encryption so a compromised relay cannot tamper with the page's JS. Funnel avoids all of that.

Consequences for the design:

- **The login is now a hard prerequisite, not a nicety.** Within ~2 minutes of the funnel going live in the spike, automated scanners were probing it. No internet exposure without the v0.1 login (and ideally pairing from v0.3).
- **Behind the funnel the TCP peer is `127.0.0.1`.** *Revised (v0.3 implementation):* `tailscaled` sets `X-Forwarded-For` to the real client address (verified: a client-supplied value does not survive), so the server attributes loopback requests to that address for the rate limit and the log (see "Login and session"). The log still leans on the device name chosen at login.
- **The local CA stays** for pure-LAN use; on the funnel path Tailscale's certificate is used instead, so no CA import is needed there.
- Setup only ever *suggests* this; enabling Tailscale and the funnel is the user's explicit choice, with the exposure spelled out.

How the app drives it (v0.3): Settings → "Internet access" has a toggle that, after a confirmation spelling out the exposure, runs the installed `tailscale` CLI: `funnel --bg --yes --https=443 https+insecure://127.0.0.1:<port>` (443 gives a URL without a port; `https+insecure` because the local server's certificate is self-signed). The choice is persisted: the funnel is turned on at each start once the server has bound (pointing at the port actually bound, so automatic port mode works), re-pointed when the port changes, turned off whenever the server stops, and removed synchronously when the app quits; a handler left behind by a crash is cleaned up at the next start. shareparty only ever touches a 443 handler it owns (`https+insecure://127.0.0.1:…`); if port 443 of the node already serves something else, enabling is refused. Before enabling it checks that Tailscale is running and the node has the `funnel` and `https` capabilities with 443 allowed. The popover's Connection menu lists the public URL while it is on.

Once the exposure has been confirmed in Settings (the first time it is turned on; persisted as `funnelConfirmed`, and implied for an installation where it was already on), the popover also shows an **"Internet access" switch** right under the server switch, shown only while the server is on (or starting): with the server off there is nothing to expose, and the server switch beside it already says "Off". Turning it on there needs no second confirmation. The row shows the state under its label (waiting, talking to Tailscale, public, or Tailscale's error; nothing when off, since the switch says so) and copies the public URL. Settings can still turn it on while the server is off, which starts the server (the public address is useless without it).

#### Automatic off

So that shareparty — above all the internet path — isn't left on by accident, it turns itself off after a time chosen in Settings (Never, 15 min, 30 min, 1, 2, 4 or 8 hours; **default 1 hour**). There is **one clock** for the whole app, shown once ("On until HH:MM" in the popover header, "Turns off at …" in Settings): it starts when the server is turned on (also at launch); turning the internet path on does **not** restart it (it only starts the server, and with it the clock, if the server was off). A **reset** (the ↻ button next to the time in the popover header, "Reset timer" in Settings) starts it over from now, as does changing the duration while on; restarts for a port, folder or encryption change don't reset it. **Two minutes before the end a notification** warns ("shareparty turns off in 2 minutes") with a "Keep on" action that resets the clock; it is a scheduled local notification (`AutoOffNotifier`), replaced on every change of the deadline and skipped when less than two minutes remain. macOS asks for notification permission the first time. When it runs out the server stops and the internet path is dropped with it — the wish itself is cleared (`funnelEnabled` = false), so it does not come back with the next start. The deadline is persisted (`autoOffAt`): one that passed while the app wasn't running clears the internet path at the next launch, and a pending one is kept, so relaunching (e.g. at login) doesn't extend the public window. The timer uses the continuous clock, so time spent asleep counts and a deadline missed during sleep fires right after wake. The pure rules (`AutoOff` in SharepartyCore) are unit-tested. *Revised:* 0.3.3 briefly had separate clocks for the server and the internet path, which showed two different times; they were merged into one (the old keys are migrated).

#### Content encryption (opt-in, in progress v0.3)

The funnel's "TLS ends on the Mac" guarantee does **not** hold on a device whose network forces TLS inspection: a corporate proxy with its own root CA (observed: a Fujitsu CA re-signs the `ts.net` certificate on the managed laptop) terminates TLS at the proxy and reads the plaintext. Against that, an optional second layer encrypts the *payloads* — file bytes and text — end to end, with a key the proxy never sees. It is **off by default** and a deliberate, user-made choice in Settings; whether blinding an employer's inspection on an employer's device is acceptable is the user's call, not the app's.

It is **transport-only**: the Mac keeps files on disk in the clear, so the popover, Reveal in Finder, drag-out and the inbox folder are unchanged. Only the bytes on the wire (inside the already-inspected TLS) carry the extra layer.

- **Key model.** The Mac mints a random 256-bit *content key*, stored in the Keychain in the clear (the same store that already holds the password hash and CA key — the threat is the wire, not the Mac). It also stores a copy *wrapped* under the password: `PBKDF2-HMAC-SHA256(password, salt) → AES-256-GCM(content key)`. After login the browser fetches `{salt, rounds, wrap}` and unwraps it locally with the password, so the proxy only ever sees the wrapped blob. A password change re-wraps; the content key itself is stable, so earlier ciphertext stays readable.
- **Content frame.** AES-256-GCM in 1 MiB chunks. Nonce = random 8-byte message id ‖ big-endian chunk index; the message id is fresh per message, so the long-lived content key never reuses a (key, nonce) pair. Each chunk's AAD binds the message id, the chunk index and a last-chunk flag, so reordering, splicing chunks from another message, and dropping the final chunk all fail to open (a dropped tail reaches EOF before a chunk marked last → truncation error). The exact bytes are pinned by a conformance vector so the Swift and browser implementations provably match.
- **Crypto choice.** AES-256-GCM + PBKDF2, done with CryptoKit/CommonCrypto on the Mac and `crypto.subtle` in the browser — **no new dependency, no WASM**, so the strict CSP is untouched. Argon2id (as used for the login hash) would need WASM in the browser; the wrap only protects a random 256-bit key, so a stretched PBKDF2 suffices.
- **Download.** The browser must decrypt before saving, so an encrypted download can no longer be a direct `<a download>` link with range/resume. Instead a Service Worker at `/sw.js` intercepts a synthetic `/__download/<handle>` navigation and answers it with an attachment whose body is a `ReadableStream`; its `pull` asks the page for the next decrypted chunk over a `MessagePort`, one credit at a time, so the browser's write-to-disk speed is the backpressure and nothing buffers the whole file. The service worker never holds a key. This streams to disk in Edge, Safari and Firefox (pattern taken from the sibling *veyq* project's `src/web/src/sw/`). **Range/resume is the one casualty**: an interrupted encrypted download restarts.
- **Upload.** The sealed frames are produced on the fly and streamed to the Mac, which decrypts them to disk — no size limit and nothing buffered. This needs a streaming fetch request body, which Chromium (Edge) allows only over HTTP/2, so the server speaks HTTP/2 via ALPN (HTTP/1.1 clients still negotiate down). Browsers without request streaming (Safari, Firefox) fall back to sealing the whole file in memory first, capped at 200 MB.
- **Scope.** Payloads are encrypted; metadata (file names, sizes, timestamps, the login itself) stays visible to the proxy. And the managed device is still the endpoint — this blinds the network proxy, not endpoint monitoring on the laptop itself.

## Architecture & tech stack

shareparty is a single app without a sandbox. The server and the menu bar run in the same process and use the same service layer.

The browser talks to the server over HTTPS only — HTTP/2 via ALPN, falling back to HTTP/1.1 — so Chromium can stream an encrypted upload body (see "Content encryption"). The popover and the Share Extension call the service layer directly.

| Component | Choice | Why |
| --- | --- | --- |
| Project | Xcode project via XcodeGen, target macOS 27, no sandbox, `LSUIElement` | Share Extension target and Developer ID signing from the start; only the extension is sandboxed |
| UI | AppKit (`NSStatusItem`, `NSPopover`) with SwiftUI content | Dropping onto the icon needs AppKit; Liquid Glass comes through SwiftUI |
| HTTP server | Hummingbird 2 (SwiftNIO) with TLS via NIOSSL | async/await, streamed uploads and downloads, SSE; dependency-free alternative: FlyingFox |
| Certificates | swift-certificates and swift-crypto | X.509 and keys directly in Swift, no OpenSSL command line |
| Database | SQLite via GRDB | Migrations and change observation for the UI |
| Web UI | HTML, CSS and vanilla JS as a bundle resource | No build step, strict CSP without inline script |
| Updates | Sparkle 2 (Swift Package, `from: 2.11.0`) | Self-updates for the direct download and the cask (`auto_updates true`); see "Updates with Sparkle" |
| Storage locations | DB in `~/Library/Application Support/shareparty`, uploads in `~/Downloads/shareparty`, secrets in the Keychain | Inbox folder configurable in settings |

### Distribution via Homebrew

shareparty ships as a cask through a personal Homebrew tap (`brew install --cask raddatzk/tap/shareparty`). Signed and notarized, the app runs without a Gatekeeper warning, even on a managed Mac. The pipeline is implemented (`scripts/`, `packaging/homebrew/`, `.github/workflows/release.yml`); operator setup and the required secrets are in [RELEASE.md](RELEASE.md).

1. A `v*` tag triggers the `Release` workflow on a macOS runner that runs the tests and builds the app (arm64, Release). *Revised (19 Dec 2026):* the runner is GitHub's `xcode-27` image (macOS 27 on Apple silicon with Xcode 27, as used locally) instead of `macos-26`; there is no `macos-27` label. The deployment target stays macOS 26.
2. Signing with "Developer ID Application" and the Hardened Runtime, inside-out (Sparkle's XPC services, `Autoupdate`, `Updater.app` and the framework first — library validation refuses a framework signed by another team —, then the embedded Share Extension, then the app). *Revised:* each embeds a Developer ID provisioning profile, which authorizes the keychain access group (see "Secrets and the Keychain") and the App Group `group.me.raddatz.shareparty`; the entitlements files add the app identifier and keychain access group to the App Group (app) and to the App Group, sandbox and user-selected-read (extension). The certificate (as a `.p12`), an App Store Connect API key and the two profiles are stored as GitHub Environment secrets.
3. Notarization with `notarytool --wait`, then `stapler staple`.
4. The stapled app is zipped (`shareparty-VERSION.zip`) and attached to the GitHub release as an asset, together with Sparkle's `appcast.xml` (written by `generate_appcast`, the zip signed with the EdDSA key).
5. A final step renders the cask from `packaging/homebrew/shareparty-cask.rb.tmpl` (version, sha256, url) and pushes it to the tap. Running the workflow by hand is a dry run: it signs and notarizes but publishes nothing.

### Updates with Sparkle

*Revised (19 Dec 2026), replacing "updates go through `brew upgrade`, no Sparkle for now":* shareparty updates itself with **Sparkle 2**, like the sibling app tapboard. The feed is the appcast on the latest GitHub release (`SUFeedURL` = `https://github.com/raddatzk/shareparty/releases/latest/download/appcast.xml`), every update is signed with shareparty's own EdDSA key (private key in the login keychain under the account `shareparty` and as the release secret `SPARKLE_PRIVATE_KEY`; public key in Info.plist via `SPARKLE_PUBLIC_KEY` in `project.yml`), and Sparkle verifies it before extracting. The app checks once a day (switchable in Settings → Updates) and on request (the button next to the version in the popover footer, "Check now" in Settings). The cask says `auto_updates true`, so `brew upgrade` leaves the app alone and Homebrew installs update themselves too; the cask is still bumped on every release for new installs. Why: users on a managed Mac rarely run `brew upgrade`, and an updater of our own would have to solve replacing a running, signed bundle safely, which Sparkle already does. Sparkle runs outside a sandbox here (the app has none), so its XPC services aren't needed but are signed anyway. A Sparkle update replaces the bundle with one of the same identity, so the data-protection keychain items stay readable.

*Built (19 Dec 2026):* `App/Sources/Updater.swift` wraps `SPUStandardUpdaterController`; it stays off in debug builds (Sparkle would replace the DerivedData build with the release) and while `SUPublicEDKey` is empty, and Settings says so. `scripts/sign-sparkle.sh` re-signs Sparkle inside-out (used by `build-app.sh` and `make sign`); `release-app.sh` refuses to release without `SUPublicEDKey` and writes `build/appcast.xml` after notarization; the workflow uploads it next to the zip. The key exists (keychain account `shareparty`, public half in project.yml).

## Data model & HTTP API

The model separates the shared content (`Share`) from everything that happens to it (`Event`). The activity log is simply the event list, grouped by share.

### Tables (SQLite)

| Table | Fields | Notes |
| --- | --- | --- |
| `share` | id (UUID), kind (fileRef / upload / text), title, text, bookmark (blob), storedPath, size, contentType, originDeviceId, createdAt, revokedAt | bookmark only for fileRef, storedPath only for upload, text only for text |
| `event` | id, shareId, action (shared / downloaded / copied / revoked / purged), deviceId, ip, userAgent, at | Append-only, never modified |
| `device` | id, name, kind (mac / browser), firstSeen, lastSeen | The Mac itself is a fixed device |
| `session` | id (random, 256 bits, stored only as a hash), deviceId, createdAt, expiresAt, lastUsedAt | Sliding expiry, e.g. 30 days |

- Downloads and copies show up in the log as `downloaded` and `copied` events. The browser reports "copied" itself after writing to the clipboard.
- A file reference is resolved through its bookmark on every download. If the file is gone, the entry shows "no longer available".
- Uploads first land as a temporary file and are moved to the inbox folder only once fully received. Duplicate names get a suffix.

### Endpoints

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/` | Web UI (static, from the app bundle) |
| POST | `/api/login` | User, password and device name; sets the session cookie |
| POST | `/api/logout` | End the session |
| GET | `/api/shares` | All shares with their events, newest first |
| POST | `/api/shares/text` | Share text |
| PUT | `/api/shares/upload` | Upload a file, streamed, name in the `X-Filename` header |
| GET | `/api/shares/{id}/download` | Download a file, writes a `downloaded` event |
| POST | `/api/shares/{id}/copied` | Reports "text copied", writes a `copied` event |
| DELETE | `/api/shares/{id}` | Delete the share and its events; an upload's stored file too (`204`, `404` if unknown) |
| GET | `/api/events` | Server-Sent Events for live updates |

The Mac app uses the same service layer as the API internally, without HTTP. That keeps the log identical on both sides.

## Security

From v0.1 on, everything runs over HTTPS with a self-generated certificate, plus a login for one user. Pairing comes later and replaces only the login, not TLS.

### Pairing vs. TLS

These are two different security goals:

- **Login or pairing** answers who may access the server (authentication).
- **TLS** makes sure nobody on the network can read or tamper with the content (confidentiality, integrity).

So pairing replaces the password login, not TLS. Without TLS, a pairing code would cross the network in plain text just like a password. Verifying the certificate through the pairing code (say, a fingerprint comparison) doesn't work in the browser, because web pages can't pin certificates.

### Secrets and the Keychain

The password hash, the CA and server keys and certificates, and the content key are generic-password items under the service `me.raddatz.shareparty`. *Revised (after v0.3.4):* they live in the **data-protection keychain**, in the access group `MDQY93XVHF.me.raddatz.shareparty`, granted by the Developer ID provisioning profiles embedded in the app and the Share Extension (a deliberate deviation from the earlier "no provisioning profile" decision). Access there follows the app's identity, not the code signature of one particular copy, so no build, path or update ever triggers a password prompt. Before, they were in the legacy login keychain, whose per-item ACL trusts specific signatures: every build macOS didn't recognize (an ad-hoc copy found by Launch Services, a rebuild) prompted for the login password once per item. `MigratingSecretStore` copies each secret over from the login keychain the first time it is read (the legacy copy stays, so an older version still finds it; deleting removes both). A build without the profile — ad-hoc or Apple Development — has no keychain entitlement and stays on the login keychain. The profiles also properly authorize the shared App Group.

### TLS with a local CA

1. On first launch, the app creates its own local CA (P-256) and uses it to issue a server certificate. The SANs are `<hostname>.local` and the current LAN IPs.
2. When the IP changes, only the server certificate is reissued. The CA stays.
3. Private keys live in the Keychain (see "Secrets and the Keychain" below).
4. Without an import, the browser shows a warning once, which you accept.
5. To get rid of the warning, import the CA certificate on Windows into your own user store ("Trusted Root Certification Authorities"). This usually works without admin rights but can be blocked by group policy. Whether it is allowed on the HP laptop is still open and will be tested in the spike. Settings show the CA fingerprint for verification.

### Login and session

- One user. The password is hashed with Argon2id (libsodium `crypto_pwhash`) and the hash is stored in the Keychain. Parameters are at least the OWASP recommendation (19 MiB memory, 2 iterations, parallelism 1), and can be higher on the Mac.
- First run: the Mac owner sets the password in the popover (a setup card, shown automatically on launch). Nothing is served until it is set — `/api/me` reports `needsSetup` and the web UI shows a "not ready yet" notice.
- Per-IP rate limit with increasing delays after failed attempts: 2 s, 4 s, 8 s … doubling up to a 5-minute cap (sized for internet exposure via the funnel). Behind the funnel the "IP" is the real client's, taken from `X-Forwarded-For` — trusted only when the TCP peer is loopback (the local `tailscaled`, which overwrites the header), and then its last entry; from any other peer the header is ignored, so it can't be used to get a fresh bucket.
- Session cookie `__Host-sp_session` with `Secure`, `HttpOnly`, `SameSite=Strict`, `Path=/`.
- All state-changing requests also check the `Origin` header (CSRF).
- Changing the password ends all sessions. There is also a "Sign out everywhere" action. Signing out single devices adds little with a shared password, because any device can sign right back in with it.

### Hardening

- Strict CSP (`default-src 'self'`, no inline script), `X-Content-Type-Options: nosniff`.
- Downloads always use `Content-Disposition: attachment`, so uploaded HTML never runs in the browser.
- Text is rendered only via `textContent`, never as HTML. Links in it become `<a>` elements built with `textContent` and an `href` set only for a parsed `http(s)` URL.
- Upload file names are sanitized. Downloads go only through the share ID, never through a path.
- The server listens only on LAN interfaces, not on VPN tunnels (configurable). The maximum upload size is configurable.
- Passwords, session IDs and cookies never end up in the log.

### Later: pairing

The menu bar shows a 6-digit code that is valid for 2 minutes. Entering it in the browser yields a long-lived device token instead of a password session. Only with pairing does revoking single devices pay off: a paired device knows no password and can't come back on its own after being revoked.

## Roadmap

Three stages. v0.1 is already useful day to day: text and uploads from the Windows laptop to the Mac, all encrypted and logged.

### v0.1 – Server, web UI, log

- [x] Xcode project (macOS 27), app without a Dock icon (`LSUIElement`), basic status item with popover
- [x] Create a local CA and server certificate, keys in the Keychain, HTTPS server starts with the app — CA and leaf persisted via `CertificateStore`; the CA stays stable across launches, the leaf is reissued when the SANs (LAN IPs) change. Live reissue while running (on IP change without a restart) is still open.
- [x] Login for one user (Argon2id), session cookie, rate limit, device name on first login
- [x] Share and copy text, in the browser and the popover
- [x] Upload from the browser into the inbox folder, streamed, with progress
- [x] Activity log with live updates (SSE) and withdraw
- [x] Release pipeline: GitHub Actions builds, signs and notarizes, and updates the cask in the Homebrew tap — `scripts/` (`build-app.sh`, `release-app.sh`, `ci-signing.sh`), `packaging/homebrew/`, `.github/workflows/release.yml`; setup and secrets in [RELEASE.md](RELEASE.md). Since v0.3.5 with Developer ID provisioning profiles like sshvault (data-protection keychain, App Group). Since 19 Dec 2026 on the `xcode-27` runner and with Sparkle 2 self-updates (appcast on the release; see "Updates with Sparkle"); the Sparkle key exists. Sanity-checked with a local ad-hoc build; a real signed/notarized run needs the Apple + tap secrets.
- [ ] **Done when:** the app is installed on the Mac via `brew install --cask`, and Edge on the HP laptop can send text and a 1 GB file to the Mac, both logged correctly

### v0.2 – Offer files from the Mac and Share Extension

- [x] Dropping onto the menu bar icon creates a file reference (bookmark) — a `DropView` over the status button accepts dropped files; each becomes a `.fileRef` share holding a bookmark (no copy). Download resolves the bookmark (full range support, reusing the upload path); withdraw revokes without touching the original. The browser shows `.fileRef` shares with size and a Download link.
- [x] Share Extension: entry in the Share menu, hand-off to the app via App Group — a sandboxed `app-extension` target (`ShareExtension/`) copies each shared file into the App Group outbox (`group.me.raddatz.shareparty`) with an atomic rename; the app's `OutboxWatcher` imports each into the inbox as an `.upload` share (same download/withdraw path as a browser upload). Entitlements: app group on the app, app group + sandbox + user-selected-read on the extension; signed inside-out by `build-app.sh`. Builds and signs (ad-hoc verified); a real signed run needs the App Group registered in the Developer portal, so the Share-menu round trip is not yet tested end-to-end.
- [x] Download in the browser, streamed, with range support for resuming — landed early (v0.1). `GET /api/shares/:id/download`, served only by share id, always `Content-Disposition: attachment`, `downloaded` event logged. Full range support: `Accept-Ranges: bytes`, single `Range` requests answered with `206 Partial Content` + `Content-Range` (seek + stream the slice), suffix and open-ended ranges, `416` with `bytes */size` for unsatisfiable ranges, `If-Range`, conditional GET via `ETag`/`Last-Modified` (`304`), and `410 Gone` for a withdrawn upload. Multi-range (`bytes=a-b,c-d`) is intentionally not supported — such a header is ignored and the whole file is returned.
- [x] Popover: inbox with drag-out, Reveal in Finder, badge for new items — the popover lists the latest few active shares (text and files); files offer Reveal in Finder and drag-out to Finder/another app (`.onDrag`), text offers copy, and every row offers Delete (hard-delete, see "Delete" above). "Show all…" opens a separate activity window (`ActivityView`) with the full history including withdrawn entries. A badge on the status item counts shares that appeared since the popover was last opened (primed at launch so existing items don't light it up).
- [x] Launch at login, settings window — a separate Settings window (`SettingsView` in its own `NSWindow`, opened from the popover) with: launch at login via `SMAppService.mainApp` (reliable only for a properly located/signed build, e.g. installed via brew; from a dev build the system may refuse and the toggle shows why), the port (default 8443; either a fixed value or automatic/kernel-chosen — see "Port" above), the inbox folder (each change restarts the server; the folder change affects new uploads only — existing files keep their absolute stored path and stay downloadable), the CA fingerprint, and changing the login password (confirmed against the current one). When a fixed port is in use the server fails to start, the status item shows an orange error glyph, and the popover points to Settings. The popover no longer shows the URLs and CA inline: they moved into a "Connection" submenu (each URL copies on click, plus "Copy CA fingerprint"), with the full fingerprint also in Settings. Withdraw-purge now deletes by the share's recorded `storedPath`, so it still works after the inbox folder was changed.
- [ ] **Done when:** a file shared by drop or the Share menu can be downloaded on Windows; after withdrawing it, the same link returns 410

### v0.3 – Convenience and security

- [ ] Pairing code as an alternative to the password, revoking single devices
- [ ] QR code in the popover, Bonjour name `shareparty.local`
- [ ] Optional expiry per share, automatic cleanup of old uploads
- [x] Opt-in internet path via Tailscale Funnel (Settings toggle, persisted, off on quit; real client IP behind the proxy; rate-limit cap 5 min) — see "Reachability and the internet path"
- [x] Internet-access switch in the popover (once confirmed in Settings) and one automatic-off clock for the whole app (default 1 h; takes the internet path down with the server; reset button, warning notification 2 min before) — see "Automatic off"
- [x] Opt-in content encryption for the internet path (AES-256-GCM payloads, password-wrapped content key, Service-Worker streaming download, streaming upload over HTTP/2) — see "Content encryption". Settings toggle turns it on; off by default
- [x] Clickable links in shared text (web UI, popover, activity window) — see "Web UI"
- [ ] Setup reachability check (content-free test from the other device), suggesting the funnel when the LAN is unreachable — see "Setup and reachability"

## Open questions & risks

The biggest risk isn't the technology but the environment: the corporate network and corporate policy can stop shareparty before a single line of code runs.

| Risk | What can happen | Mitigation |
| --- | --- | --- |
| Corporate policy | Exchanging data between devices, or running a server on the work Mac, isn't allowed (DLP) | Clarify with IT before use |
| MDM on the Mac | Incoming connections are blocked even though the app is signed and notarized | Test early with a minimal server |
| Network | Client isolation on the corporate Wi-Fi or a VPN keeps the devices from seeing each other | Test early; the UI shows reachable addresses |
| CA import on Windows | Importing into the user certificate store is blocked by group policy | Test in the spike; otherwise the one-time warning per browser remains |
| Clipboard in the browser | `navigator.clipboard` needs a secure context; whether that holds after accepting a certificate warning is unclear | Test in Edge, fallback `document.execCommand('copy')` |
| `.local` names | The Windows laptop can't resolve `<hostname>.local` on the corporate network | Always show the IP too, both in the certificate |
| File access (TCC) | When downloading a reference from Desktop, Documents or Downloads, macOS asks for access or denies it | Check behavior with bookmarks; if needed, point to the permission in System Settings |

### Still to decide

- [ ] Test: can the CA certificate be imported into the user store on the HP laptop?
- [ ] How long are texts and uploads kept (forever, expiry date, cleanup after X days)?
- [ ] Upload size limit and location of the inbox folder
- [x] Argon2id library: **Swift-Sodium (libsodium)**. Argon2Swift was dropped — it compiles x86 SSE2 code (`opt.c`) that fails to build on arm64; libsodium builds cleanly from source and is notarization-friendly.
- [x] HTTP server: **Hummingbird 2** (see Architecture).
- [ ] Should withdrawing an upload delete the file by default?
- [x] Bundle ID `me.raddatz.shareparty`, App Group `group.me.raddatz.shareparty`, team `MDQY93XVHF` (sshvault prefix).

## Notes for building with Claude Code

Start with a small spike against the risks. Only then build the actual scaffold.

1. **Spike first:** A minimal HTTPS server on the Mac with a self-signed certificate and a test page with an upload and a copy button. Open it from Edge on the HP laptop, and try importing the CA certificate into the Windows user store. This shows early whether the network, MDM, certificate and clipboard cooperate. Results: [spike/SPIKE.md](../spike/SPIKE.md).
2. **Generate the project from text:** Generate the Xcode project with XcodeGen from a `project.yml`. Claude Code then edits YAML instead of `.pbxproj`, and builds run through `xcodebuild`.
3. **Core as a local Swift package:** `SharepartyCore` (models, store, services, certificates) and `SharepartyServer` (routes) run without the app target and can be tested quickly with `swift test`. The app target contains only AppKit/SwiftUI.
4. **Write down conventions:** Swift 6 with strict concurrency, `@Observable` for UI state, the store as an actor, tests with Swift Testing. This goes into a [CLAUDE.md](../CLAUDE.md) in the repo.
5. **Hand over this concept:** This file. The roadmap checklists serve as the task list.
