#!/bin/zsh
# Generate, build and sign build/shareparty.app.
#
#   scripts/build-app.sh                                       sign with "Developer ID Application"
#                                                              (secure timestamp), as released
#   IDENTITY="Apple Development" scripts/build-app.sh          development certificate
#   IDENTITY=- scripts/build-app.sh                            ad-hoc (local smoke test, no account)
#
# Only a Developer ID build shares the released app's Keychain access (its designated requirement):
# launching any other build makes macOS ask for the login password once per Keychain item. The
# unsigned intermediate in build/products is removed after assembly, so Launch Services never picks
# it as "shareparty".
#
# A Developer ID build embeds a Developer ID provisioning profile in the app and in the Share
# Extension (profiles/ locally, the release secrets in CI): they authorize the keychain access group
# (data-protection keychain, no password prompts) and the shared App Group (group.me.raddatz.shareparty).
# The app, the embedded extension and Sparkle are signed inside-out with the hardened runtime.
#
# VERSION (default: git describe) sets CFBundleShortVersionString; CFBundleVersion is the commit
# count, which is what Sparkle compares. SPARKLE_PUBLIC_KEY (default: the value in project.yml) is
# stamped into SUPublicEDKey; a release refuses to build without it (scripts/release-app.sh). Packages
# are cloned into build/SourcePackages, so Sparkle's tools sit at
# build/SourcePackages/artifacts/sparkle/Sparkle/bin. The result is build/shareparty.app.
set -euo pipefail

REPO="${0:A:h:h}"
OUT="$REPO/build/shareparty.app"
PRODUCTS="$REPO/build/products"
BUNDLE_ID="me.raddatz.shareparty"
IDENTITY="${IDENTITY:-Developer ID Application}"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
VERSION="${VERSION:-$(git -C "$REPO" describe --tags --always --dirty 2>/dev/null || echo dev)}"
SHORT="$(print -r -- "${VERSION#v}" | grep -oE '^[0-9]+(\.[0-9]+){0,2}' || echo 0.0.0)"
BUILDNUM="$(git -C "$REPO" rev-list --count HEAD 2>/dev/null || echo 1)"

say() { echo "build-app: $*" >&2; }

cd "$REPO"

say "generate the Xcode project"
xcodegen generate >/dev/null

say "build shareparty $VERSION (arm64, Release)"
/bin/rm -rf "${PRODUCTS:?}"
xcodebuild -project shareparty.xcodeproj -scheme shareparty -configuration Release \
  -destination 'generic/platform=macOS' \
  -clonedSourcePackagesDirPath "$REPO/build/SourcePackages" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  CONFIGURATION_BUILD_DIR="$PRODUCTS" \
  ${SPARKLE_PUBLIC_KEY:+SPARKLE_PUBLIC_KEY="$SPARKLE_PUBLIC_KEY"} \
  build >/dev/null

say "assemble $OUT"
/bin/rm -rf "${OUT:?}"
mkdir -p "$REPO/build"
/bin/cp -Rf "$PRODUCTS/shareparty.app" "$OUT"
# Drop the unsigned intermediate: Launch Services would otherwise register it and may launch it
# instead of the installed app, and its signature never matches the Keychain items.
"$LSREGISTER" -u "$PRODUCTS/shareparty.app" 2>/dev/null || true
/bin/rm -rf "${PRODUCTS:?}/shareparty.app" "${PRODUCTS:?}/shareparty.app.dSYM"

# Stamp the version the release is cut for (project.yml carries only a placeholder).
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $SHORT" "$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILDNUM" "$OUT/Contents/Info.plist"

# Notarization needs a secure timestamp; local/ad-hoc builds skip the network round trip.
TS=--timestamp=none
[[ "$IDENTITY" == Developer\ ID* ]] && TS=--timestamp

APP_ENTITLEMENTS="$REPO/App/shareparty.entitlements"
EXT_ENTITLEMENTS="$REPO/ShareExtension/ShareExtension.entitlements"

# Developer ID builds embed the provisioning profiles (APP_PROFILE / EXT_PROFILE, default profiles/,
# from the release secrets in CI) and sign with the entitlements they authorize: the keychain access
# group for the data-protection keychain and the App Group. Other identities have no profile and get
# the plain entitlements; the app then falls back to the login keychain.
if [[ "$IDENTITY" == Developer\ ID* ]]; then
  APP_PROFILE="${APP_PROFILE:-$REPO/profiles/shareparty.provisionprofile}"
  EXT_PROFILE="${EXT_PROFILE:-$REPO/profiles/ShareExtension.provisionprofile}"
  for profile in "$APP_PROFILE" "$EXT_PROFILE"; do
    [[ -f "$profile" ]] || { say "missing provisioning profile $profile (docs/RELEASE.md)"; exit 1; }
  done
  /bin/cp -f "$APP_PROFILE" "$OUT/Contents/embedded.provisionprofile"
  for appex in "$OUT"/Contents/PlugIns/*.appex(N); do
    /bin/cp -f "$EXT_PROFILE" "$appex/Contents/embedded.provisionprofile"
  done
  APP_ENTITLEMENTS="$REPO/App/shareparty-developer-id.entitlements"
  EXT_ENTITLEMENTS="$REPO/ShareExtension/ShareExtension-developer-id.entitlements"
fi

say "sign with \"$IDENTITY\""
# Sign inside-out, hardened runtime everywhere, no get-task-allow: Sparkle's helpers and framework
# first (scripts/sign-sparkle.sh; library validation refuses a framework signed by another team),
# any other embedded framework (there is none today — the Swift package links statically), then the
# embedded Share Extension with its own entitlements, then the app bundle with its App Group
# entitlement.
"$REPO/scripts/sign-sparkle.sh" "$OUT" "$IDENTITY" --options runtime "$TS"
for item in "$OUT"/Contents/Frameworks/*(N); do
  [[ "$item" == */Sparkle.framework ]] && continue
  codesign --force --options runtime "$TS" --sign "$IDENTITY" "$item"
done
for appex in "$OUT"/Contents/PlugIns/*.appex(N); do
  codesign --force --options runtime "$TS" --entitlements "$EXT_ENTITLEMENTS" --sign "$IDENTITY" "$appex"
done
codesign --force --options runtime "$TS" --entitlements "$APP_ENTITLEMENTS" --sign "$IDENTITY" "$OUT"
codesign --verify --strict --deep "$OUT"

key=$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$OUT/Contents/Info.plist" 2>/dev/null || true)
say "ok: $OUT ($SHORT build $BUILDNUM, updates ${key:+signed with key ${key[1,8]}…}${key:-off: no SUPublicEDKey})"
codesign -dv "$OUT" 2>&1 | grep -E '^(Identifier|TeamIdentifier|Authority=Apple Development|Authority=Developer ID|Signature)' || true
