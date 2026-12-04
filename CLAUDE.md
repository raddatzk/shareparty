# shareparty

Menu bar app for macOS 27: the Mac hosts an HTTPS server with a web UI, so other devices (above all a locked-down Windows laptop) exchange files and text with it through a browser. Every share and pickup lands in an activity log.

**Vision, use cases, architecture, data model, API, security and roadmap are in [docs/CONCEPT.md](docs/CONCEPT.md). Read it before every change; record deviations from the concept there.** The roadmap checklists in it are the task list.

**Project language is English: code, comments, UI texts, logs, docs and commit messages.**

## Status

Scaffold in place. The spike ([spike/](spike/), [spike/SPIKE.md](spike/SPIKE.md)) proved the risks; the real app is now a Swift package plus an XcodeGen app target that build and test. Feature work follows the v0.1 roadmap in CONCEPT.md (login, upload/download, SSE, withdraw, release pipeline). The release pipeline (`scripts/`, `packaging/`, `.github/workflows/`) is not set up yet — model it on `../sshvault`.

Scaffold TODOs already in the code: the local CA is generated fresh each launch instead of living in the Keychain (browser warning cert changes between launches); the server certificate is not reissued on IP changes; there is no login yet; drag-and-drop onto the status item and the inbox are v0.2.

## Layout

- `project.yml` – XcodeGen project: the `shareparty` app target (AppKit status item + SwiftUI popover, `LSUIElement`, no sandbox). Run `make generate` after editing it; `shareparty.xcodeproj` and `App/Info.plist` are generated and not in git. The sandboxed Share Extension target comes in v0.2.
- `Packages/Shareparty/` – one local Swift package with two library products:
  - `SharepartyCore` – models, GRDB store (`Store` actor), certificates (`LocalCA`), host/interface helpers. No AppKit, no Hummingbird.
  - `SharepartyServer` – Hummingbird 2 server (`SharepartyServer`), request context, security-headers middleware and routes, on top of the core services.
  - Tests (`swift test`) cover both without the app target.
- `App/Sources/` – AppKit/SwiftUI app: `main.swift` (accessory app), `AppDelegate`, `StatusItemController` (NSStatusItem + NSPopover), `PopoverView` (SwiftUI), `ServerController` (`@Observable`, owns the in-process server and store). Calls the core services directly, never over HTTP.
- `App/Resources/Web/` – the web UI (HTML, CSS, vanilla JS, no build step), copied into the bundle as a `Web/` folder and served from there.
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

- The app's server binds `0.0.0.0:8443`. If a spike instance is still running there, the app's server cannot bind and `ServerController` reports `.failed` — stop the other process first.
- min macOS is 26.0 (Liquid Glass / Tahoe), one below the concept's "macOS 27", so the app also runs on Tahoe; revisit if a 27-only API is needed.
- Shell pitfalls: `cp` may be aliased to `cp -i` (in scripts use `/bin/cp -f`); `rm` on variables only with `"${VAR:?}"`.
- The spike's CA is not trusted by the Claude browser pane; check the page there with `swift run SpikeServer --plain` (HTTP on 127.0.0.1 only).
