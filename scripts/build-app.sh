#!/bin/zsh
# Generate, build and sign build/shareparty.app.
#
#   scripts/build-app.sh                                       sign with "Apple Development"
#   IDENTITY="Developer ID Application" scripts/build-app.sh   for distribution (secure timestamp)
#   IDENTITY=- scripts/build-app.sh                            ad-hoc (local smoke test, no account)
#
# shareparty needs no provisioning profile: the app is non-sandboxed and uses the default login
# keychain. It does carry two entitlements files — the app and the sandboxed Share Extension share an
# App Group (group.me.raddatz.shareparty) — which are applied at signing time. The app and the
# embedded extension are signed inside-out with the hardened runtime, which is enough for notarization
# (App Groups work with a Developer ID signature; no profile needed).
#
# VERSION (default: git describe) sets the bundle's version keys. The result is build/shareparty.app.
set -euo pipefail

REPO="${0:A:h:h}"
OUT="$REPO/build/shareparty.app"
PRODUCTS="$REPO/build/products"
BUNDLE_ID="me.raddatz.shareparty"
IDENTITY="${IDENTITY:-Apple Development}"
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
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  CONFIGURATION_BUILD_DIR="$PRODUCTS" \
  build >/dev/null

say "assemble $OUT"
/bin/rm -rf "${OUT:?}"
mkdir -p "$REPO/build"
/bin/cp -Rf "$PRODUCTS/shareparty.app" "$OUT"

# Stamp the version the release is cut for (project.yml carries only a placeholder).
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $SHORT" "$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILDNUM" "$OUT/Contents/Info.plist"

# Notarization needs a secure timestamp; local/ad-hoc builds skip the network round trip.
TS=--timestamp=none
[[ "$IDENTITY" == Developer\ ID* ]] && TS=--timestamp

APP_ENTITLEMENTS="$REPO/App/shareparty.entitlements"
EXT_ENTITLEMENTS="$REPO/ShareExtension/ShareExtension.entitlements"

say "sign with \"$IDENTITY\""
# Sign inside-out, hardened runtime everywhere, no get-task-allow: embedded frameworks/dylibs first
# (there usually are none — the Swift package links statically), then the embedded Share Extension
# with its own entitlements, then the app bundle with its App Group entitlement.
for item in "$OUT"/Contents/Frameworks/*(N); do
  codesign --force --options runtime "$TS" --sign "$IDENTITY" "$item"
done
for appex in "$OUT"/Contents/PlugIns/*.appex(N); do
  codesign --force --options runtime "$TS" --entitlements "$EXT_ENTITLEMENTS" --sign "$IDENTITY" "$appex"
done
codesign --force --options runtime "$TS" --entitlements "$APP_ENTITLEMENTS" --sign "$IDENTITY" "$OUT"
codesign --verify --strict "$OUT"

say "ok: $OUT ($SHORT build $BUILDNUM)"
codesign -dv "$OUT" 2>&1 | grep -E '^(Identifier|TeamIdentifier|Authority=Apple Development|Authority=Developer ID|Signature)' || true
