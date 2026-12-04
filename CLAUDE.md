# shareparty

Menu bar app for macOS 27: the Mac hosts an HTTPS server with a web UI, so other devices (above all a locked-down Windows laptop) exchange files and text with it through a browser. Every share and pickup lands in an activity log.

**Vision, use cases, architecture, data model, API, security and roadmap are in [docs/CONCEPT.md](docs/CONCEPT.md). Read it before every change; record deviations from the concept there.** The roadmap checklists in it are the task list.

**Project language is English: code, comments, UI texts, logs, docs and commit messages.**

## Status

Spike phase (CONCEPT.md, "Notes for building with Claude Code", step 1): [spike/](spike/) is a throwaway Swift package with a minimal HTTPS server and a test page; results in [spike/SPIKE.md](spike/SPIKE.md). The app scaffold (XcodeGen, `SharepartyCore`, `SharepartyServer`) comes after the spike results from the HP laptop.

## Layout (planned, see CONCEPT.md "Architecture & tech stack")

- `project.yml` – XcodeGen project: app target (AppKit status item + SwiftUI popover, `LSUIElement`, no sandbox) and later the sandboxed Share Extension. The `.xcodeproj` is generated and not in git.
- `Packages/SharepartyCore` – models, GRDB store (actor), services, certificates (swift-certificates, swift-crypto). No AppKit.
- `Packages/SharepartyServer` – Hummingbird 2 routes on top of the core services.
- `App/` – AppKit/SwiftUI only; calls the core services directly, never over HTTP.
- `Web/` – the web UI: HTML, CSS, vanilla JS, no build step, served from the app bundle.
- `scripts/`, `packaging/homebrew/`, `.github/workflows/release.yml` – release pipeline as in sshvault (`../sshvault`): tag `v*` → build, Developer ID signing, notarization, GitHub release, cask in `raddatzk/homebrew-tap`.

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
cd spike && swift build && swift run SpikeServer   # spike: https://<host>.local:8443
```

- Shell pitfalls: `cp` may be aliased to `cp -i` (in scripts use `/bin/cp -f`); `rm` on variables only with `"${VAR:?}"`.
- The spike's CA is not trusted by the Claude browser pane; check the page there with `swift run SpikeServer --plain` (HTTP on 127.0.0.1 only).
