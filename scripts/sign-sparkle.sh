#!/bin/zsh
# Re-sign the Sparkle.framework embedded in an app inside-out with our identity: its XPC services,
# the installer helper and the updater app, then the framework (the order Sparkle's documentation
# gives). The hardened runtime's library validation only loads frameworks signed by the same team, so
# Sparkle (signed by its own project) must carry ours; notarization also wants every nested
# executable signed with the hardened runtime and a timestamp. Called by scripts/build-app.sh and
# `make sign` before they sign the Share Extension and the app; does nothing without Sparkle.
#
#   scripts/sign-sparkle.sh APP IDENTITY [CODESIGN_OPTION…]
#
# CODESIGN_OPTIONs go to every codesign call, e.g. --options runtime --timestamp for a release.
set -euo pipefail

APP="${1:?usage: sign-sparkle.sh APP IDENTITY [CODESIGN_OPTION…]}"
IDENTITY="${2:?usage: sign-sparkle.sh APP IDENTITY [CODESIGN_OPTION…]}"
shift 2

SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
[[ -d "$SPARKLE" ]] || exit 0

OPTS=("$@")
# sign [EXTRA_OPTION…] PATH
sign() { codesign --force "${OPTS[@]}" "${@[1,-2]}" --sign "$IDENTITY" "${@[-1]}"; }

B="$SPARKLE/Versions/B"
[[ -d "$B/XPCServices/Installer.xpc" ]] && sign "$B/XPCServices/Installer.xpc"
[[ -d "$B/XPCServices/Downloader.xpc" ]] && sign --preserve-metadata=entitlements "$B/XPCServices/Downloader.xpc"
sign "$B/Autoupdate"
sign "$B/Updater.app"
sign "$SPARKLE"
