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
`../sshvault`, minus the provisioning profile that project needs: shareparty's app is
non-sandboxed and uses the default login keychain, so **no provisioning profile** is
required. The app does embed a sandboxed Share Extension, so two entitlements files are
applied at signing (both targets share the App Group `group.me.raddatz.shareparty`); the
app and the extension are signed inside-out with the hardened runtime, which notarizes
without a profile (App Groups work with a Developer ID signature). The App Group must be
registered once in the Developer portal (see below).

## Scripts

| Script | What it does |
| --- | --- |
| [`scripts/build-app.sh`](../scripts/build-app.sh) | xcodegen generate → `xcodebuild` Release (arm64) → assemble `build/shareparty.app` → stamp version → codesign. `IDENTITY` picks the identity: `Apple Development` (default), `Developer ID Application` (distribution, adds a secure `--timestamp`), or `-` (ad-hoc, local smoke test). |
| [`scripts/release-app.sh`](../scripts/release-app.sh) | For a tag: build with Developer ID, notarize (`notarytool --wait`), staple, zip to `build/shareparty-VERSION.zip`, render the cask and commit it to the tap checkout. `--dry-run` skips the tag checks and uses the current checkout. |
| [`scripts/ci-signing.sh`](../scripts/ci-signing.sh) | CI only: imports the Developer ID identity and the notary API key into a temporary keychain (`setup`), and removes them again (`cleanup`). Refuses to run outside a CI runner. |

Local ad-hoc smoke test (no Apple account, no network):

```bash
IDENTITY=- scripts/build-app.sh
```

## One-time setup

### 1. Apple Developer

- Enroll in the Apple Developer Program (team `MDQY93XVHF`).
- Create a **Developer ID Application** certificate and install it in your login
  keychain (Xcode → Settings → Accounts → Manage Certificates, or developer.apple.com).
- Create an **App Store Connect API key** (Users and Access → Integrations → App Store
  Connect API) with the *Developer* role. Download the `AuthKey_XXXXXXXXXX.p8` **once** —
  it cannot be downloaded again. Note the **Key ID** and the **Issuer ID**.
- Register the **App Group** `group.me.raddatz.shareparty` (Certificates, Identifiers &
  Profiles → Identifiers → App Groups). The app and the Share Extension share it to hand
  over files; without it the Share Extension's drop-off folder never appears and the
  feature is a no-op (the app still runs). No provisioning profile is needed — the entitlement
  is applied directly at signing.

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
