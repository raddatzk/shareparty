#!/bin/zsh
# Build, notarize and package shareparty.app for a release tag, write the Sparkle appcast and render
# the Homebrew cask (docs/RELEASE.md).
#
#   scripts/release-app.sh TAG [TAP_DIR]
#   scripts/release-app.sh --dry-run [TAP_DIR]   current checkout, no tag checks (to try it out)
#
#   TAG      a tag on HEAD, e.g. v0.1.0; the working tree must be clean
#   TAP_DIR  checkout of the tap (homebrew-tap): the cask goes to TAP_DIR/Casks/shareparty.rb and
#            is committed there, not pushed. Without it the cask is printed to stdout.
#
# Needs: the "Developer ID Application" identity in the keychain search list and notarytool
# credentials — the keychain profile "shareparty-notary" (xcrun notarytool store-credentials,
# NOTARY_PROFILE=name for another), or an App Store Connect API key through NOTARY_KEY (path to the
# AuthKey_….p8), NOTARY_KEY_ID and NOTARY_ISSUER (empty for an individual key); the Developer ID
# provisioning profiles (see scripts/build-app.sh); the Sparkle EdDSA key — in the login keychain
# under the account "shareparty" (Sparkle's generate_keys put it there) or a file through
# SPARKLE_KEY_FILE (CI) — and its public half in project.yml (SPARKLE_PUBLIC_KEY). CI uses the API
# key and scripts/ci-signing.sh. This script never handles passwords.
#
# Result: build/shareparty-VERSION.zip (signed, notarized, stapled; for Sparkle and Homebrew),
# build/shareparty-VERSION.dmg (the same app with a link to Applications, signed, notarized,
# stapled; for downloading by hand, scripts/release-dmg.sh) and build/appcast.xml (the update feed,
# signed with the EdDSA key). Nothing is uploaded, pushed or published; the commands for that are
# printed at the end.
set -euo pipefail

REPO_DIR="${0:A:h:h}"
NOTARY_PROFILE="${NOTARY_PROFILE:-shareparty-notary}"
if [[ -n "${NOTARY_KEY:-}" ]]; then
  NOTARY_AUTH=(--key "$NOTARY_KEY" --key-id "${NOTARY_KEY_ID:?NOTARY_KEY_ID must be set with NOTARY_KEY}")
  if [[ -n "${NOTARY_ISSUER:-}" ]]; then NOTARY_AUTH+=(--issuer "$NOTARY_ISSUER"); fi
  NOTARY_DESC="API key ${NOTARY_KEY_ID}"
else
  NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
  NOTARY_DESC="keychain profile '$NOTARY_PROFILE'"
fi
DRY=0
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY=1
  shift
  TAG="$(git -C "$REPO_DIR" describe --tags --always --dirty)"
else
  TAG="${1:-}"
  [[ -n "$TAG" ]] || { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
  shift
fi
TAP_DIR="${1:-}"
VERSION="${TAG#v}"

die() { echo "release-app: $*" >&2; exit 1; }
say() { echo "release-app: $*" >&2; }

origin=$(git -C "$REPO_DIR" remote get-url origin 2>/dev/null) || die "no 'origin' remote"
slug=$(print -r -- "$origin" | sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$##')
homepage="https://github.com/$slug"

if (( ! DRY )); then
  [[ "$TAG" == v[0-9]* ]] || die "tag must look like v1.2.3: $TAG"
  [[ "$(git -C "$REPO_DIR" rev-parse -q --verify "refs/tags/$TAG^{commit}")" == "$(git -C "$REPO_DIR" rev-parse HEAD)" ]] ||
    die "HEAD is not at $TAG (git checkout $TAG)"
  [[ -z "$(git -C "$REPO_DIR" status --porcelain --untracked-files=no)" ]] || die "working tree has changes"
fi
security find-identity -v -p codesigning | grep -q "Developer ID Application" ||
  die "no 'Developer ID Application' identity in the keychain"
if [[ -n "${NOTARY_KEY:-}" ]]; then
  [[ -f "$NOTARY_KEY" ]] || die "NOTARY_KEY: no such file: $NOTARY_KEY"
  xcrun notarytool history "${NOTARY_AUTH[@]}" >/dev/null ||
    die "notarytool does not accept the $NOTARY_DESC (key, key ID, issuer)"
else
  xcrun notarytool history "${NOTARY_AUTH[@]}" >/dev/null 2>&1 ||
    die "notarytool profile '$NOTARY_PROFILE' not found (xcrun notarytool store-credentials $NOTARY_PROFILE …)"
fi

say "build $TAG"
IDENTITY="Developer ID Application" VERSION="$TAG" "$REPO_DIR/scripts/build-app.sh" >&2
APP="$REPO_DIR/build/shareparty.app"
ZIP="$REPO_DIR/build/shareparty-$VERSION.zip"
DMG="$REPO_DIR/build/shareparty-$VERSION.dmg"
SPARKLE_BIN="$REPO_DIR/build/SourcePackages/artifacts/sparkle/Sparkle/bin"
key=$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$APP/Contents/Info.plist" 2>/dev/null || true)
[[ -n "$key" ]] || die "no SUPublicEDKey: set SPARKLE_PUBLIC_KEY in project.yml (docs/RELEASE.md, 'Sparkle key')"

say "notarize with the $NOTARY_DESC (this takes a minute or two)"
/bin/rm -f "${ZIP:?}"
ditto -c -k --keepParent "$APP" "$ZIP"
result=$(xcrun notarytool submit "$ZIP" "${NOTARY_AUTH[@]}" --wait --output-format json)
nstatus=$(print -r -- "$result" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))')
id=$(print -r -- "$result" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))')
if [[ "$nstatus" != "Accepted" ]]; then
  xcrun notarytool log "$id" "${NOTARY_AUTH[@]}" >&2 || true
  die "notarization $nstatus (id $id)"
fi

say "staple and package"
xcrun stapler staple -q "$APP"
/bin/rm -f "${ZIP:?}"
ditto -c -k --keepParent "$APP" "$ZIP"
spctl -a -t exec "$APP" || die "Gatekeeper does not accept the stapled app"
sha=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
say "$ZIP ($sha)"

say "disk image"
NOTARY_PROFILE="$NOTARY_PROFILE" "$REPO_DIR/scripts/release-dmg.sh" "$APP" "$DMG"

# The update feed: one item for this release, its enclosure the zip on the GitHub release, signed
# with the EdDSA key. The app reads it from releases/latest/download/appcast.xml (SUFeedURL).
say "appcast"
FEED_DIR="$REPO_DIR/build/appcast"
/bin/rm -rf "${FEED_DIR:?}"
mkdir -p "$FEED_DIR"
/bin/cp -f "$ZIP" "$FEED_DIR/"
# shareparty's own key: the keychain account "shareparty" (generate_keys --account shareparty), or a file.
key_args=(--account shareparty)
[[ -n "${SPARKLE_KEY_FILE:-}" ]] && key_args=(--ed-key-file "$SPARKLE_KEY_FILE")
"$SPARKLE_BIN/generate_appcast" "${key_args[@]}" \
  --download-url-prefix "$homepage/releases/download/$TAG/" \
  --full-release-notes-url "$homepage/releases/tag/$TAG" \
  --link "$homepage" --maximum-versions 1 "$FEED_DIR" >&2
grep -q 'sparkle:edSignature=' "$FEED_DIR/appcast.xml" || die "the appcast has no EdDSA signature"
/bin/cp -f "$FEED_DIR/appcast.xml" "$REPO_DIR/build/appcast.xml"
say "build/appcast.xml"

cask=$(sed -e "s#{{HOMEPAGE}}#$homepage#g" -e "s#{{VERSION}}#$VERSION#g" -e "s#{{SHA256}}#$sha#g" \
  "$REPO_DIR/packaging/homebrew/shareparty-cask.rb.tmpl" | sed '1,3d')

if [[ -z "$TAP_DIR" ]]; then
  print -r -- "$cask"
else
  git -C "$TAP_DIR" rev-parse --git-dir >/dev/null 2>&1 || die "$TAP_DIR is not a git repository"
  mkdir -p "$TAP_DIR/Casks"
  print -r -- "$cask" > "$TAP_DIR/Casks/shareparty.rb"
  say "wrote $TAP_DIR/Casks/shareparty.rb"
  if (( DRY )); then
    say "dry run: not committed in the tap"
  else
    git -C "$TAP_DIR" add Casks/shareparty.rb
    git -C "$TAP_DIR" diff --cached --quiet -- Casks/shareparty.rb ||
      git -C "$TAP_DIR" commit -q -m "shareparty $VERSION" -- Casks/shareparty.rb
    say "committed $(git -C "$TAP_DIR" log -1 --format='%h %s')"
  fi
fi

if (( ! DRY )) && [[ -z "${CI:-}" ]]; then
  cat >&2 <<EOF
release-app: publish (in this order: the cask and the appcast point at the uploaded zip):
  gh release create $TAG "$DMG" "$ZIP" "$REPO_DIR/build/appcast.xml" --title "shareparty $VERSION" --notes-from-tag   # in $REPO_DIR; or: gh release upload $TAG "$DMG" "$ZIP" "$REPO_DIR/build/appcast.xml" --repo $slug
  ${TAP_DIR:+git -C $TAP_DIR push}
EOF
fi
