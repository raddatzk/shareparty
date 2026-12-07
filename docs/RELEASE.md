# Releasing shareparty

A release builds `shareparty.app` as a signed, notarized, stapled arm64 bundle,
publishes it as a GitHub release asset (`shareparty-VERSION.zip`), and updates the
Homebrew cask in [raddatzk/homebrew-tap](https://github.com/raddatzk/homebrew-tap) so
users get it with:

```bash
brew install --cask raddatzk/tap/shareparty
```

The pipeline lives in [`scripts/`](../scripts), [`packaging/`](../packaging) and
[`.github/workflows/release.yml`](../.github/workflows/release.yml). It is modelled on
`../sshvault`. Like sshvault, a Developer ID build embeds **Developer ID provisioning
profiles** — one for the app, one for the sandboxed Share Extension. They authorize the
app's keychain access group, so its secrets live in the data-protection keychain and no
build ever triggers a login-password prompt (CONCEPT.md "Secrets and the Keychain"), and
the App Group `group.me.raddatz.shareparty` both targets share. The app and the extension
are signed inside-out with the hardened runtime. Locally the profiles live in the
git-ignored `profiles/` folder, in CI they come from the release secrets.

## Scripts

| Script | What it does |
| --- | --- |
| [`scripts/build-app.sh`](../scripts/build-app.sh) | xcodegen generate → `xcodebuild` Release (arm64) → assemble `build/shareparty.app` → stamp version → codesign. `IDENTITY` picks the identity: `Developer ID Application` (default, as released, adds a secure `--timestamp`), `Apple Development`, or `-` (ad-hoc, local smoke test). With Developer ID it embeds `APP_PROFILE` / `EXT_PROFILE` (default `profiles/shareparty.provisionprofile` and `profiles/ShareExtension.provisionprofile`) and signs with the `*-developer-id.entitlements`; it stops if a profile is missing. Removes its unsigned intermediate in `build/products` afterwards. |
| [`scripts/release-app.sh`](../scripts/release-app.sh) | For a tag: build with Developer ID, notarize (`notarytool --wait`), staple, zip to `build/shareparty-VERSION.zip`, render the cask and commit it to the tap checkout. `--dry-run` skips the tag checks and uses the current checkout. |
| [`scripts/ci-signing.sh`](../scripts/ci-signing.sh) | CI only: imports the Developer ID identity and the notary API key into a temporary keychain and decodes the two provisioning profiles (`setup`), and removes them again (`cleanup`). Refuses to run outside a CI runner. |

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

### 2. The Homebrew tap

- Create the public repo `raddatzk/homebrew-tap` if it does not exist. The cask is written
  to `Casks/shareparty.rb`; the folder is created on first run.

### 3. Local releases (optional)

To cut a release from your Mac instead of CI, store the notary credentials once as a
keychain profile:

```bash
xcrun notarytool store-credentials shareparty-notary \
  --key /path/to/AuthKey_XXXXXXXXXX.p8 --key-id KEY_ID --issuer ISSUER_ID
```

Then, on a clean checkout at the tag, with the tap cloned alongside:

```bash
git checkout v0.1.0
scripts/release-app.sh v0.1.0 ../homebrew-tap   # build, notarize, staple, zip, render+commit cask
# the script prints the two publish commands (gh release create …, git -C ../homebrew-tap push)
```

`NOTARY_PROFILE=name` selects another keychain profile; `NOTARY_KEY` / `NOTARY_KEY_ID` /
`NOTARY_ISSUER` use an API key file directly instead of a profile.

### 4. CI secrets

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
| `TAP_TOKEN` | A fine-grained PAT with **Contents: read and write** on `raddatzk/homebrew-tap`, so CI can push the cask. |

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
   staple, a GitHub release with `shareparty-0.1.0.zip`, and a cask commit pushed to the
   tap. Watch it under the repo's Actions tab.
4. Verify: `brew update && brew install --cask raddatzk/tap/shareparty`.

### Dry run

Trigger the workflow by hand (Actions → Release → *Run workflow*) to exercise the whole
path — tests, build, real signing and notarization — **without** publishing: no GitHub
release, no tap commit. The notarized zip is kept as a workflow artifact (`shareparty-app`,
7 days) so you can download and check it.
