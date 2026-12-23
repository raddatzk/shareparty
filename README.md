# shareparty

A menu bar app that turns your Mac into the hub for passing files and text to other devices. The other side only needs a browser: nothing gets installed there.

- **Upload to the Mac** from any browser, streamed into an inbox folder, with progress.
- **Offer files from the Mac** by dropping them onto the menu bar icon or through the Share menu. The Mac keeps only a reference, no copy.
- **Share text** both ways; one click copies it, and links in it are clickable.
- **Downloads resume** after a dropped connection, even for very large files.
- **Live updates** in the browser and in the popover, without reloading.
- **An activity log** of who shared what, and who picked it up when. Anything can be deleted at any time.
- **Secure by default:** HTTPS with a certificate authority the app creates itself, a password login with a rate limit, and nothing served before the password is set.
- **Reachable from outside when you need it:** an opt-in internet address through [Tailscale Funnel](https://tailscale.com/kb/1223/funnel), for a laptop behind a corporate VPN that can't see your network. It turns itself off after a time you choose.
- **Content encryption, opt-in:** files and text are encrypted between the browser and the Mac, so a company proxy that inspects HTTPS sees only ciphertext.

## Install

```bash
brew install --cask raddatzk/tap/shareparty
```

Or download `shareparty-….dmg` from the [latest release](https://github.com/raddatzk/shareparty/releases/latest), open it and drag shareparty to Applications. It is signed with Developer ID and notarized.

Requires macOS 26 or later on Apple silicon.

### Updates

shareparty updates itself with [Sparkle](https://sparkle-project.org): it checks for a new version once a day (Settings → General, or a right click on the menu bar icon). For that reason `brew upgrade` leaves it alone; to update with Homebrew anyway:

```bash
brew upgrade --cask --greedy shareparty
```

### Uninstall

```bash
brew uninstall --cask shareparty
```

`--zap` also removes the activity log, the uploaded files and the logs. The password, the certificate authority and the content key stay in the Keychain; delete the `shareparty` entries in Keychain Access to remove them too.

## Getting started

1. **Set a password.** shareparty lives in the menu bar. On first start the popover asks for a password; until it is set, the browser only sees "not ready yet".
2. **Open the address on the other device.** "Copy Address" in the popover lists every address the Mac is reachable on (its `.local` name and each IP, port 8443 by default); a click copies one. Open it in a browser on the other device, and allow incoming connections if macOS asks.
3. **Accept the certificate once.** The browser warns the first time, because the certificate comes from shareparty's own authority. Compare its fingerprint with the one in Settings, then continue. To get rid of the warning for good, import the authority's certificate into the other device's trusted roots.
4. **Sign in and share.** Give the device a name at the first sign-in; it appears in the activity log next to everything it shares or picks up.

On the Mac, drop files onto the menu bar icon or use Share → shareparty in any app. The popover shows the latest items with copy, Reveal in Finder and drag-out; "Show all…" opens the whole activity.

The app is in English and German, following the system language; the page follows the language of the browser.

**Settings** has Open at Login, the port (fixed, or automatic when 8443 is taken), the inbox folder, the certificate fingerprint, the password, the automatic off (from 15 minutes to 8 hours or never, 1 hour by default, with a warning two minutes before), the internet address, content encryption and updates.

### The internet address

When the other device can't reach the Mac on your network, typically behind a forced corporate VPN, turn on **Internet access** in Settings. shareparty asks the installed [Tailscale](https://tailscale.com) to publish it as `https://<your-mac>.<tailnet>.ts.net`, with a certificate every browser trusts. It needs Tailscale with Funnel allowed for your Mac. The address is public, so the password is the only gate: choose a strong one. The address goes away with the automatic off, when the server stops and when shareparty quits.

## Build

Building needs Xcode 27 (the macOS 27 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
make test     # core and server tests, no app needed
```

```bash
make run      # build and launch the menu bar app
```

The design, the security model and the roadmap are in [docs/CONCEPT.md](docs/CONCEPT.md), the first measurements in [spike/SPIKE.md](spike/SPIKE.md), and how a release is made in [docs/RELEASE.md](docs/RELEASE.md).

## License

MIT, see [LICENSE](LICENSE).
