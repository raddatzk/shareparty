# shareparty

Menu bar app for macOS 27: the Mac hosts an HTTPS server with a web UI, so other devices (above all a locked-down Windows laptop) exchange files and text with it through a browser. Every share and pickup lands in an activity log.

**Vision, use cases, architecture, data model, API, security and roadmap are in [docs/CONCEPT.md](docs/CONCEPT.md). Read it before every change; record deviations from the concept there.** The roadmap checklists in it are the task list.

**Project language is English: code, comments, UI texts, logs, docs and commit messages.**

## Status

Scaffold in place and login shipped. The spike ([spike/](spike/), [spike/SPIKE.md](spike/SPIKE.md)) proved the risks; the real app is a Swift package plus an XcodeGen app target that build and test. Login + first-run setup is done: Argon2id (Swift-Sodium) password in the Keychain, `__Host-sp_session` cookie, per-IP rate limit, Origin/CSRF check, a first-run setup card in the popover, and a web login/gating flow. Text share/copy (with logged copy events), delete (`DELETE /api/shares/:id`, replaced withdraw in v0.3), and file upload (streamed to the inbox, with browser progress; delete removes the file) are done. Live updates run over SSE (`GET /api/events`): the `Store` broadcasts a change on every mutation and the web UI re-fetches via `EventSource` (no more polling). Download (`GET /api/shares/:id/download`, attachment, `downloaded` event) is in, with full HTTP range/resume: `Accept-Ranges`, `206`/`Content-Range`, `416`, `If-Range`, `ETag`/`Last-Modified` (`304`), `404` for a deleted share and `410` for one withdrawn before v0.3 (multi-range is ignored → whole file). JSON dates are encoded as ISO8601. The release pipeline is in: `scripts/` (`build-app.sh`, `release-app.sh`, `ci-signing.sh`), `packaging/homebrew/`, and `.github/workflows/release.yml` build/sign/notarize/staple the app, publish `shareparty-VERSION.zip` to a GitHub release, and push the cask to `raddatzk/homebrew-tap`; see [docs/RELEASE.md](docs/RELEASE.md) for setup and secrets. Developer ID builds embed two Developer ID provisioning profiles (app + Share Extension; local copies in the git-ignored `profiles/`, CI secrets `APP_PROFILE_BASE64`/`EXT_PROFILE_BASE64`) and sign with the `*-developer-id.entitlements` (app identifier, keychain access group `MDQY93XVHF.me.raddatz.shareparty`, App Group); other identities use the plain entitlements. Secrets live in the data-protection keychain (`MigratingSecretStore` copies them over from the login keychain on first read; builds without the profile fall back to the login keychain), so no build triggers keychain password prompts. Sanity-checked with a local ad-hoc build (`IDENTITY=- scripts/build-app.sh`); a real signed/notarized run still needs the Apple Developer ID + App Store Connect secrets, the tap repo, and the App Group `group.me.raddatz.shareparty` registered in the portal. v0.1's remaining work is the real end-to-end test (install via `brew`, send text + a 1 GB file from the HP laptop).

The local CA and server certificate are persisted in the Keychain (`CertificateStore`): the CA (and its fingerprint) stays stable across launches, and the server certificate is reissued only when the LAN IPs change (checked at start, not live). v0.2 in progress: dropping files on the status item is wired up (`DropView` → `.fileRef` bookmark shares, no copy; served through the existing download path with ranges), and the sandboxed Share Extension (`ShareExtension/`) hands shared files to the app through the App Group `group.me.raddatz.shareparty` — the extension copies each into an outbox, the app's `OutboxWatcher` imports them into the inbox as `.upload` shares. The popover shows the latest few active shares (text + files) with Reveal in Finder and drag-out (`.onDrag` with a plain file URL, not a file promise, so Java apps like IntelliJ accept the drop); "Show all…" opens a separate activity window (`ActivityView`/`ActivityWindowController`) with the full history (withdrawn entries included). Every row's destructive action is Delete — a hard delete via `Store.delete` (removes the record + events; purges the file for uploads, never a `.fileRef` original), a deliberate deviation from the always-logged principle; the browser's Delete does the same. The status item shows a badge for shares that arrived since it was last opened. Launch at login + settings window are done: a separate Settings window (`SettingsView`/`SettingsWindowController`, opened from the popover) with launch at login (`SMAppService`, reliable only for a properly located/signed build), editable server port and inbox folder (each restarts the server; folder change applies to new uploads only, existing files keep their absolute path), the CA fingerprint, and password change (confirmed against the current password). The popover's URLs + CA moved out of the main view into a "Connection" submenu; withdraw-purge deletes by the share's `storedPath` so it survives an inbox-folder change. Still open in v0.2: the real Share-menu test (needs the App Group provisioned). The server certificate is not reissued live while the server is already running (only on the next start). Uploads stream to disk with synchronous `FileHandle` writes inside the async body loop — correct and constant-memory, but blocking per chunk; switch to `NIOFileSystem` async writes if it ever matters.

v0.3: the opt-in internet path via Tailscale Funnel is in. `TailscaleFunnel` (SharepartyCore) drives the installed `tailscale` CLI (`funnel --bg --yes --https=443 https+insecure://127.0.0.1:<port>`, off via `funnel --https=443 off`), touching only a 443 handler it owns. `ServerController` persists the choice (`UserDefaults` key `funnelEnabled`), enables it once the server has bound, turns it off on stop and synchronously on quit (`shutdown()`), and serializes CLI calls. Settings has an "Internet access" toggle with a confirmation; the popover's Connection menu shows the public `https://<node>.ts.net/` URL. Behind the funnel the real client IP comes from `X-Forwarded-For`, trusted only from a loopback peer (`ForwardedClientMiddleware`); the login lockout doubles up to a 5-minute cap. Once confirmed in Settings (`funnelConfirmed`), the popover has its own "Internet access" switch, shown only while the server is on (Settings can still turn it on while off, which starts the server). Automatic off (`AutoOff` in SharepartyCore, one timer in `ServerController`): a single clock (`autoOffMinutes`, default 1 h; deadline `autoOffAt` persisted) started with the server (turning the internet path on doesn't restart it), reset from the popover header or Settings, with a warning notification 2 minutes before (`AutoOffNotifier`, "Keep on" resets); when it runs out the server stops and the funnel wish is cleared, also across relaunch. Still open in v0.3: the setup reachability check.

Opt-in content encryption (CONCEPT.md "Content encryption") is in: a transport-only layer that encrypts payloads so a TLS-inspecting proxy (corporate root CA) sees only ciphertext; files on disk stay in the clear. `ContentCrypto` (SharepartyCore) defines AES-256-GCM frames (1 MiB chunks, nonce = msgId‖index, AAD binds msgId/index/last-flag) and a PBKDF2+AES-GCM key envelope, pinned by a conformance vector; `ContentKeyStore` keeps a random content key in the Keychain plus a password-wrapped copy. The server (`ContentEncryption` in the config) decrypts uploads streaming to disk and seals downloads into a frame stream (Range/conditional-GET skipped, `X-Encrypted: 1`), serves the wrap at `GET /api/content-key`, and carries text shares as base64 frames; `/api/me.encryption` tells the browser. The browser half is dependency-free (`crypto.js` via `crypto.subtle`, key held in sessionStorage) with a key-free Service Worker (`sw.js`) for the streaming download; encrypted upload streams the frames (needs HTTP/2, so the server now uses `.http2Upgrade` via ALPN) with a 200 MB buffered fallback for non-Chromium. `ServerController` persists the toggle (`UserDefaults` key `contentEncryptionEnabled`), provisions/re-wraps the key at setup and password change, and a Settings section turns it on (needs the password) or off; the popover's Connection menu shows a lock when on. Not yet exercised end-to-end in a real browser.

The server port defaults to `8443` (CONCEPT.md "Port"). If it is already in use the server fails to start, the status item shows an orange error glyph, and the popover points to Settings. In Settings the port is either fixed (any value, persisted in `UserDefaults` key `fixedPort`) or automatic (`portMode` = `automatic`): automatic binds port 0 and the kernel picks a free port each start, read back via the server's `onBound`/`onServerRunning` callback and reflected in the shown URL. The spike still uses `8443`, so run the app in automatic mode (or on another fixed port) if the spike is up at the same time.

## Layout

- `project.yml` – XcodeGen project: the `shareparty` app target (AppKit status item + SwiftUI popover, `LSUIElement`, no sandbox) and the `ShareExtension` app-extension target (sandboxed), embedded into the app's `Contents/PlugIns`. Both carry a `CODE_SIGN_ENTITLEMENTS` file for the shared App Group. Run `make generate` after editing it; `shareparty.xcodeproj` and the generated `Info.plist`s are not in git.
- `ShareExtension/` (`ShareViewController`, entitlements) and `Shared/` (`AppGroup`, compiled into both the app and the extension) – the Share Extension and the App Group layout it shares with the app.
- `Packages/Shareparty/` – one local Swift package with two library products:
  - `SharepartyCore` – models, GRDB store (`Store` actor), certificates (`LocalCA`), host/interface helpers. No AppKit, no Hummingbird.
  - `SharepartyServer` – Hummingbird 2 server (`SharepartyServer`), request context, security-headers middleware and routes, on top of the core services.
  - Tests (`swift test`) cover both without the app target.
- `App/Sources/` – AppKit/SwiftUI app: `main.swift` (accessory app), `AppDelegate`, `StatusItemController` (NSStatusItem + NSPopover), `PopoverView` (SwiftUI), `ServerController` (`@Observable`, owns the in-process server and store). Calls the core services directly, never over HTTP.
- `App/Resources/Web/` – the web UI (HTML, CSS, vanilla JS, no build step), copied into the bundle as a `Web/` folder and served from there.
- `App/Resources/shareparty.icon` – the app icon, an Icon Composer file: `icon.json` plus SVG layers (background, devices, arrows, confetti) drawn on the old 824-pt tile and mapped full-bleed via their viewBox. `ASSETCATALOG_COMPILER_APPICON_NAME: shareparty` in `project.yml` makes Info.plist name it. No SF Symbols in it (their license forbids app icons).
- `Makefile` – `make test` (package), `make build` (xcodegen + xcodebuild, signing off), `make run` (launch the app).

## Conventions

- Swift 6 language mode with strict concurrency. UI state with `@Observable`, the store as an actor.
- Tests with Swift Testing (`import Testing`). Core and server are testable with `swift test`, without the app target.
- Feature branches and pull requests into `main`. Tests first.
- Web UI: strict CSP (`default-src 'self'`, no inline script or style), render user content only via `textContent`, downloads always `Content-Disposition: attachment`.
- Never log passwords, session IDs or cookies. No keys or secrets in git; at runtime they live in the Keychain.
- Keep dependencies to those named in CONCEPT.md; commit `Package.resolved`.
- Identifiers follow sshvault: bundle ID prefix `me.raddatz.`, team `MDQY93XVHF` (to be confirmed in CONCEPT.md "Still to decide").

## Commands

```bash
make test                     # Core + Server tests (swift test, no app target)
```

```bash
make build                    # xcodegen generate + xcodebuild (code signing off)
```

```bash
make run                      # build and launch the menu bar app
```

```bash
cd spike && swift run SpikeServer    # the throwaway spike: https://<host>.local:8443
```

- The app's server binds `0.0.0.0` on port `8443` by default; change it in Settings (fixed port in `UserDefaults` key `fixedPort`, or `portMode` = `automatic` for a kernel-chosen port). If a fixed port is already taken, `ServerController` reports `.failed` (status item shows an error, popover links to Settings) — pick another port, switch to automatic, or stop the other process. The spike stays on `8443`. To reset to the default port, remove the `fixedPort`/`portMode` defaults.
- min macOS is 26.0 (Liquid Glass / Tahoe), one below the concept's "macOS 27", so the app also runs on Tahoe; revisit if a 27-only API is needed.
- Shell pitfalls: `cp` may be aliased to `cp -i` (in scripts use `/bin/cp -f`); `rm` on variables only with `"${VAR:?}"`.
- The spike's CA is not trusted by the Claude browser pane; check the page there with `swift run SpikeServer --plain` (HTTP on 127.0.0.1 only).
