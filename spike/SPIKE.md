# Spike – results

Questions from [docs/CONCEPT.md](../docs/CONCEPT.md), "Open questions & risks". Throwaway code in this folder: a Swift package with a Hummingbird 2 HTTPS server, its own local CA (swift-certificates, P-256) and a test page for upload, download, clipboard and SSE. Each result the page measures is also printed in the Mac's terminal as `REPORT PASS|FAIL`.

Mac: macOS 27.2, Xcode 27.2, Swift 6.4.2, Hummingbird 2.29, swift-certificates 1.21.

## On the Mac alone (done)

| Question | Result | Evidence |
|---|---|---|
| HTTPS server with Hummingbird 2 + NIOSSL, cert from swift-certificates? | **Yes.** Local CA (P-256, `CA:TRUE pathlen:0`, keyCertSign) and a leaf for `<LocalHostName>.local`, `localhost`, every LAN IPv4 and `127.0.0.1` (EKU serverAuth, 397 days). `curl --cacert` accepts it via `.local` and via the IP. | `openssl s_client`, `curl --cacert out/ca.crt.pem` |
| CA stays the same across restarts? | **Yes.** Same fingerprint after restart; `/ca.crt` (DER) matches `out/ca.crt.pem`. | `openssl x509 -fingerprint -sha256` |
| Streamed upload of a large file? | **Yes.** 2 GiB via `PUT /upload` in 5.3 s on loopback (~390 MiB/s); server RSS 23 MiB idle, peak 33 MiB. Temporary file, moved on completion, duplicates get ` (2)`. | `ps -o rss`, `cmp` of the roundtrip |
| Streamed download? | **Yes.** 2 GiB via `FileIO` peak RSS 63 MiB; generated 1 GiB at ~450 MB/s. | same |
| File names from the browser? | `../..%2Fevil name ä.bin` → `evil name ä.bin`. `Content-Disposition` with ASCII fallback and `filename*=UTF-8''…` (NFC; APFS returns NFD names). | `curl -D -` |
| Strict CSP without inline script? | **Yes.** Page, JS and CSS work under `default-src 'self'; script-src 'self'; …`; no console errors in Chromium. | Browser pane |
| SSE through Hummingbird? | **Yes.** `ResponseBody` with a write loop; the page reloads on `changed`. | Browser pane, `curl -N` |
| Clipboard fallback? | **Works.** In the Claude browser pane `navigator.clipboard.writeText` was denied ("Write permission denied") and `execCommand('copy')` succeeded, so the fallback chain does its job. Says nothing about Edge yet. | `REPORT` lines |
| HEAD requests | Not routed by `router.get` (404). Irrelevant for browsers; note for the real server. | `curl -I` |

## Internet path via Tailscale Funnel (4 Dec)

Since GlobalProtect tunnels the local subnet (see question 1), the local-network path is closed on the corporate laptop. Tested an internet path instead: Tailscale Funnel on the Mac terminates TLS with a public Let's Encrypt certificate and proxies to the spike running as plain HTTP on `127.0.0.1:8480`.

Setup: `brew install --cask tailscale-app`, log in, enable HTTPS and Funnel in the admin console (both one-time), then `tailscale funnel --bg 8480`. Public URL: `https://<host>.<tailnet>.ts.net/`.

| Question | Result | Evidence |
|---|---|---|
| Reachable from the public internet? | **Yes**, HTTP 200. | `curl` from the Mac's WAN path |
| Valid, trusted certificate (no warning, no CA import)? | **Yes.** Let's Encrypt, `CN=<host>.<tailnet>.ts.net`, `ssl_verify_result=0`. This removes the whole CA-import risk on the internet path. | `openssl s_client`, `curl` without `--cacert` |
| CSP / nosniff survive the proxy? | **Yes**, headers pass through unchanged. | `curl -D -` |
| Text, upload, download, SSE through the funnel? | **Yes.** Text 201; 20 MiB upload, roundtrip identical; SSE `changed` event received. | functional `curl` run |
| Client IP in the log? | **Lost:** the server sees `127.0.0.1` for every request, because the funnel proxies from localhost. The activity log must then lean on the device name (chosen at login), not the IP. Funnel is anonymous, so no Tailscale user header. | upload `from` field |

**Security note:** a funnel is open to anyone with the URL. The spike has no auth, so it must be turned off right after testing (`tailscale funnel --https=443 off`). For the real app, the v0.1 login is a hard prerequisite before any funnel/internet exposure.

### HP laptop, internet path (4 Dec)

Edge on the HP (Windows, `Edg/158`) reached the funnel URL **through GlobalProtect** — `*.ts.net` is not blocked by the corporate filter, and outbound HTTPS to the funnel is not tunneled away like the local subnet. From the HP's environment report:

| Question | Result |
|---|---|
| Edge opens the funnel URL through GlobalProtect? | **Yes.** |
| Secure context with the valid cert? | **Yes**, `secureContext=true`. |
| Clipboard API available (not just execCommand)? | **Yes**, `clipboardAPI=true`. An actual copy button click on the HP is still worth confirming. |
| SSE in Edge? | **Yes**, `first event received`. |
| 1 GB upload / download speed over the real WAN? | Still to measure from the HP. |

**Real-world security confirmation:** within ~2 minutes of the funnel going live, automated scanners probed `/.env`, `/config.json`, `/CLAUDE.md`, `/.github/copilot-instructions.md` and similar (all 404). Public exposure is probed immediately — the v0.1 login is non-negotiable before any internet exposure, and the funnel is turned off after testing.

## On the HP laptop, local network (closed by GlobalProtect)

Fill in the results; the terminal on the Mac shows each `REPORT` line with the laptop's IP.

| # | Question | Result |
|---|---|---|
| 1 | Does the laptop reach the Mac at all (Wi-Fi client isolation, VPN, firewall)? Which address works: `https://<name>.local:8443` or `https://<IP>:8443`? | **No, first try (4 Dec):** `https://<mac-lan-ip>:8443` not reachable from the HP while GlobalProtect is connected (it may not be possible to turn it off). No request reached the server; Mac side checked: listening on `*:8443`, macOS firewall off, no VPN on the Mac. **Cause:** both devices are in the same Wi-Fi (HP and Mac on the same `192.168.x.0/24`, same gateway), but GlobalProtect adds a route for the local `/24` and `0.0.0.0/0` via its own adapter (`Ethernet 2`) with metric 1, above the Wi-Fi routes (291 / 35). Only the GlobalProtect gateway itself goes via Wi-Fi. So the local subnet is tunneled on purpose ("no direct access to local network" in the GlobalProtect configuration); `Test-NetConnection` uses `Ethernet 2`, ping and TCP time out. Changing routes needs admin rights and GlobalProtect would restore them. |
| 2 | Does the Mac accept the incoming connection (macOS firewall prompt, MDM)? | |
| 3 | Edge shows the certificate warning; can it be accepted ("Advanced → Continue")? | |
| 4 | After accepting the warning: is `Secure context` `true`, does "Clipboard API" pass, or only "execCommand fallback"? | |
| 5 | Can `shareparty-spike-ca.crt` be imported into *Current User → Trusted Root Certification Authorities* without admin rights (group policy)? Is the warning gone after restarting Edge? | |
| 6 | Upload of a 1 GB file from Edge: speed over Wi-Fi, does it finish? | |
| 7 | Download of the 1 GiB test file in Edge: speed, any SmartScreen/DLP warning? | |
| 8 | SSE badge "connected" in Edge, and does a text shared from another browser appear live? | |
| 9 | Does `.local` resolve on the corporate network (if not: IP only)? | |

## How to run

```bash
cd spike
swift run SpikeServer                # https://0.0.0.0:8443, files in spike/out
swift run SpikeServer --port 9443 --out /tmp/sp
swift run SpikeServer --plain        # HTTP on 127.0.0.1 only, to check the page in a browser without the CA
```

On start it prints the CA fingerprint and the URLs to open. `spike/out/` holds the CA key (`ca.key.pem`, mode 600), the CA certificate and the uploads; it is not in git. Delete it to start with a new CA.

To trust the CA on the Mac itself (optional, for Safari/Chrome on the Mac): open `out/ca.crt.pem` in Keychain Access, set "Always Trust", and remove it again after the spike.

## Consequences

- **The LAN-only path cannot serve the corporate laptop.** GlobalProtect tunnels the local subnet, and that is not ours to change. The vision's "no internet" non-goal is revised: an **opt-in internet path via Tailscale Funnel** is the realistic way to reach that device. See CONCEPT.md "Setup and reachability" and "Reachability and the internet path".
- **Setup must lead with a reachability check**, not assume the LAN works: show the addresses, have the user test from the other device, and offer the internet path when the LAN fails.
- **Tailscale Funnel is confirmed end to end** from the real laptop: reachable through GlobalProtect, valid Let's Encrypt certificate (no CA import, secure context, clipboard API works), text/upload/download/SSE all fine.
- **The login is a hard prerequisite** before any internet exposure — the funnel was probed by scanners within minutes.
- **Keep the local CA** for pure-LAN use; the funnel path uses Tailscale's certificate.
- **Server:** the HTTP stack (Hummingbird 2 + NIOSSL + swift-certificates) holds up — streamed 2 GiB in/out at flat ~30–60 MiB RSS. Carry these into `SharepartyCore`/`SharepartyServer`. Minor: route `HEAD` too, and keep the NFC-normalized `Content-Disposition`.

The throwaway spike code stays in `spike/` as a reference; the real server is built fresh in the Swift packages.
