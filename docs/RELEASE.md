# Releasing shareparty

A release builds `shareparty.app` as a signed, notarized, stapled arm64 bundle,
publishes it as a GitHub release with a disk image (`shareparty-VERSION.dmg`, for
downloading by hand), a zip (`shareparty-VERSION.zip`, for Sparkle and Homebrew) and
Sparkle's update feed (`appcast.xml`), and updates the Homebrew cask in
[raddatzk/homebrew-tap](https://github.com/raddatzk/homebrew-tap) so users get it with:

```bash
brew install --cask raddatzk/tap/shareparty
```

People without Homebrew download the disk image from the release, open it and drag the
app to Applications. Installed copies update themselves with Sparkle 2 (CONCEPT.md "Updates with Sparkle"):
they read `https://github.com/raddatzk/shareparty/releases/latest/download/appcast.xml`
once a day and install an update only if it is signed with shareparty's EdDSA key. The
cask says `auto_updates true`, so `brew upgrade` leaves the app alone.

> **Not yet possible:** the Sparkle key has not been created, so `SPARKLE_PUBLIC_KEY` in
> `project.yml` is empty. Until then no build updates itself, `release-app.sh` refuses to
> release and the workflow stops at the missing `SPARKLE_PRIVATE_KEY` secret. Create the
> key first: [Sparkle key](#2-sparkle-key).

The pipeline lives in [`scripts/`](../scripts), [`packaging/`](../packaging) and
[`.github/workflows/release.yml`](../.github/workflows/release.yml). It is modelled on
`../sshvault`. Like sshvault, a Developer ID build embeds **Developer ID provisioning
profiles** — one for the app, one for the sandboxed Share Extension. They authorize the
app's keychain access group, so its secrets live in the data-protection keychain and no
build ever triggers a login-password prompt (CONCEPT.md "Secrets and the Keychain"), and
the App Group `group.me.raddatz.shareparty` both targets share. The app and the extension
are signed inside-out with the hardened runtime, starting with Sparkle's helpers and
framework (re-signed with our identity: the hardened runtime's library validation refuses a
framework signed by another team). Locally the profiles live in the git-ignored
`profiles/` folder, in CI they come from the release secrets.

The workflow runs on GitHub's `xcode-27` image (macOS 27 on Apple silicon with Xcode 27,
the toolchain used locally); there is no `macos-27` label. The app's deployment target
stays macOS 26 (`deploymentTarget` and `LSMinimumSystemVersion` in `project.yml`).

## Scripts

| Script | What it does |
| --- | --- |
| [`scripts/build-app.sh`](../scripts/build-app.sh) | xcodegen generate → `xcodebuild` Release (arm64) → assemble `build/shareparty.app` → stamp version → codesign. `IDENTITY` picks the identity: `Developer ID Application` (default, as released, adds a secure `--timestamp`), `Apple Development`, or `-` (ad-hoc, local smoke test). With Developer ID it embeds `APP_PROFILE` / `EXT_PROFILE` (default `profiles/shareparty.provisionprofile` and `profiles/ShareExtension.provisionprofile`) and signs with the `*-developer-id.entitlements`; it stops if a profile is missing. Clones the packages into `build/SourcePackages` (Sparkle's tools: `build/SourcePackages/artifacts/sparkle/Sparkle/bin`), stamps `SPARKLE_PUBLIC_KEY` (env, default `project.yml`) into `SUPublicEDKey`, and says whether the build updates itself. Removes its unsigned intermediate in `build/products` afterwards. |
| [`scripts/sign-sparkle.sh`](../scripts/sign-sparkle.sh) | Re-signs the embedded `Sparkle.framework` inside-out (XPC services, `Autoupdate`, `Updater.app`, the framework) with our identity. Used by `build-app.sh` (hardened runtime, timestamp) and `make sign`. |
| [`scripts/release-app.sh`](../scripts/release-app.sh) | For a tag: build with Developer ID (refuses without `SUPublicEDKey`), notarize (`notarytool --wait`), staple, zip to `build/shareparty-VERSION.zip`, package the stapled app as `build/shareparty-VERSION.dmg` (`scripts/release-dmg.sh`), write `build/appcast.xml` with Sparkle's `generate_appcast` (one item, signed with the EdDSA key from the keychain account `shareparty` or `SPARKLE_KEY_FILE`), render the cask and commit it to the tap checkout. `--dry-run` skips the tag checks and uses the current checkout. |
| [`scripts/make-dmg.sh`](../scripts/make-dmg.sh) | The disk image window: the app on the left, the Applications link on the right, a background in shareparty's colour with an arrow and "Drag shareparty to Applications" (`packaging/dmg/background.swift`, 1x and 2x). The layout comes from [dmgbuild](https://github.com/dmgbuild/dmgbuild) (`packaging/dmg/settings.py`), which writes the window settings without Finder scripting, so it runs on CI; it is installed once into the venv `build/dmgbuild` at a pinned version. Mounts the image to check the app inside still verifies, then signs the image with the given identity. Used by `release-dmg.sh`. |
| [`scripts/release-dmg.sh`](../scripts/release-dmg.sh) | The release's disk image: `make-dmg.sh` with Developer ID on the stapled app, then notarize, staple and check with Gatekeeper. Used by `release-app.sh` and `attach-dmg.sh`. |
| [`scripts/attach-dmg.sh`](../scripts/attach-dmg.sh) | For a release that is already out: takes the app from its zip (nothing is rebuilt), makes the disk image with `release-dmg.sh` and uploads it to that release. Run by the **Disk image** workflow (Actions → Disk image → Run workflow, with the tag). |
| [`scripts/ci-signing.sh`](../scripts/ci-signing.sh) | CI only: imports the Developer ID identity and the notary API key into a temporary keychain, decodes the two provisioning profiles and writes the Sparkle private key to a file (`setup`), and removes them again (`cleanup`). Refuses to run outside a CI runner. |

Local ad-hoc smoke test (no Apple account, no network):

```bash
IDENTITY=- scripts/build-app.sh
```

Only a Developer ID build with the profiles (the default, and `make build` once `profiles/` is filled) uses the data-protection keychain. An ad-hoc or Apple Development build has no profile, so it falls back to the login keychain, where macOS asks for the login password once per shareparty item and again after every rebuild — don't leave such builds lying around where Launch Services can find them as "shareparty".

## One-time setup

### 1. Apple Developer

- Enroll in the Apple Developer Program (team `MDQY93XVHF`).
- Create a **Developer ID Application** certificate and install it in your login
  keychain (Xcode → Settings → Accounts → Manage Certificates, or developer.apple.com).
- Create an **App Store Connect API key** (Users and Access → Integrations → App Store
  Connect API) with the *Developer* role. Download the `AuthKey_XXXXXXXXXX.p8` **once** —
  it cannot be downloaded again. Note the **Key ID** and the **Issuer ID**.
- Register the **App Group** `group.me.raddatz.shareparty` (Certificates, Identifiers &
  Profiles → Identifiers → App Groups, description e.g. `shareparty App Group`). The app
  and the Share Extension share it to hand over files.
- Register the explicit **App IDs** `me.raddatz.shareparty` and
  `me.raddatz.shareparty.ShareExtension` (descriptions without special characters, e.g.
  `shareparty` / `shareparty Share Extension`), each with the **App Groups** capability
  set to `group.me.raddatz.shareparty`.
- Create a **Developer ID** provisioning profile for each App ID (Profiles → Distribution
  → Developer ID → Developer ID Application, your Developer ID certificate) and download
  them into `profiles/` as `shareparty.provisionprofile` and
  `ShareExtension.provisionprofile` (the folder is git-ignored). They expire with the
  certificate; renew all of them together.

### 2. Sparkle key

Sparkle signs every update with an EdDSA key. shareparty has its own, in the keychain
account `shareparty` (like its separate notary profile). Create it once on your Mac; the
private key goes into the login keychain, the public key is printed:

```bash
IDENTITY=- scripts/build-app.sh   # once, if build/SourcePackages doesn't exist yet: fetches Sparkle's tools
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account shareparty
```

(Remove the ad-hoc `build/shareparty.app` afterwards, see the note on ad-hoc builds above.)

- Put the printed public key into `project.yml` as `SPARKLE_PUBLIC_KEY` and commit it (it
  is public). From then on every release build can update itself; builds without it say
  "This build doesn't update itself" in Settings, and debug builds never update.
- Export the private key for CI, store it as the secret `SPARKLE_PRIVATE_KEY`, delete the
  file (see [CI secrets](#5-ci-secrets)):
  `generate_keys --account shareparty -x sparkle-private-key.txt`.
- **Don't lose it.** Without the private key no installed copy accepts an update again;
  keep a backup (the exported text in a password manager).
  `generate_keys --account shareparty -p` prints the public key again, `-f file` imports
  the private key on another Mac.

### 3. The Homebrew tap

- Create the public repo `raddatzk/homebrew-tap` if it does not exist. The cask is written
  to `Casks/shareparty.rb`; the folder is created on first run.

### 4. Local releases (optional)

To cut a release from your Mac instead of CI, store the notary credentials once as a
keychain profile:

```bash
xcrun notarytool store-credentials shareparty-notary \
  --key /path/to/AuthKey_XXXXXXXXXX.p8 --key-id KEY_ID --issuer ISSUER_ID
```

Then, on a clean checkout at the tag, with the tap cloned alongside:

```bash
git checkout v0.1.0
scripts/release-app.sh v0.1.0 ../homebrew-tap   # build, notarize, staple, zip, disk image, appcast, render+commit cask
# the script prints the publish commands (gh release create … dmg zip appcast.xml, git -C ../homebrew-tap push)
```

`NOTARY_PROFILE=name` selects another keychain profile; `NOTARY_KEY` / `NOTARY_KEY_ID` /
`NOTARY_ISSUER` use an API key file directly instead of a profile. The Sparkle key comes
from the login keychain (account `shareparty`); `SPARKLE_KEY_FILE` points at an exported
one instead.

### 5. CI secrets

CI is the normal path. The release workflow runs in the `release` GitHub Environment;
add these secrets to it (repo → Settings → Environments → `release`). Restrict the
environment's deployment branches/tags to `v*` tags (and `main` for dry runs).

| Secret | How to produce it |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | Export the Developer ID Application identity (cert **+** private key) from Keychain Access as a `.p12`, then `base64 -i identity.p12 \| pbcopy`. |
| `DEVELOPER_ID_P12_PASSWORD` | The password you set when exporting the `.p12`. |
| `NOTARY_API_KEY_BASE64` | `base64 -i AuthKey_XXXXXXXXXX.p8 \| pbcopy`. |
| `NOTARY_API_KEY_ID` | The API key's Key ID. |
| `NOTARY_API_ISSUER_ID` | The API key's Issuer ID. |
| `APP_PROFILE_BASE64` | `base64 -i profiles/shareparty.provisionprofile \| pbcopy` (the app's Developer ID profile). |
| `EXT_PROFILE_BASE64` | `base64 -i profiles/ShareExtension.provisionprofile \| pbcopy` (the Share Extension's). |
| `SPARKLE_PRIVATE_KEY` | The contents of the file `generate_keys --account shareparty -x` wrote (see [Sparkle key](#2-sparkle-key)). |
| `TAP_TOKEN` | A fine-grained PAT with **Contents: read and write** on `raddatzk/homebrew-tap`, so CI can push the cask. |

The Sparkle key with `gh` (read from the file, so it stays out of the shell history), then
delete the file:

```bash
gh secret set SPARKLE_PRIVATE_KEY --env release --repo raddatzk/shareparty < sparkle-private-key.txt
rm sparkle-private-key.txt
gh secret list --env release --repo raddatzk/shareparty
```

None of these ever leave the job: `ci-signing.sh` puts them in a throwaway keychain with a
random password and masks that password in the log, and `cleanup` runs with `if: always()`.

## Cutting a release

1. Make sure `main` is green and the version is right (the bundle version is derived from
   the tag; `CFBundleVersion` is the commit count).
2. Tag and push:

   ```bash
   git tag v0.1.0
   git push origin v0.1.0
   ```

3. The `Release` workflow runs on the `v*` tag: tests, Developer ID build, notarization,
   staple, the appcast, a GitHub release with `shareparty-0.1.0.dmg`, `shareparty-0.1.0.zip` and `appcast.xml`,
   and a cask commit pushed to the tap. Watch it under the repo's Actions tab.
4. Verify: `brew update && brew install --cask raddatzk/tap/shareparty`; an older
   installed copy finds the update with a right click on the menu bar icon or Settings → General →
   Check now.

### Dry run

Trigger the workflow by hand (Actions → Release → *Run workflow*) to exercise the whole
path — tests, build, real signing, notarization and the appcast — **without** publishing:
no GitHub release, no tap commit. The notarized disk image, zip and `appcast.xml` are kept as a
workflow artifact (`shareparty-app`, 7 days) so you can download and check them.
