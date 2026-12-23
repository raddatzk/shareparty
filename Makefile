# shareparty. The core/server package tests run without the app; the app is generated with XcodeGen
# and built with xcodebuild.

PACKAGE := Packages/Shareparty
SCHEME := shareparty
CONFIG := Debug

# Sign local builds with a stable identity so their Keychain access (the designated requirement) matches
# the released app's: same Developer ID team and bundle id. Otherwise xcodebuild leaves an ad-hoc
# signature whose hash changes every build, and macOS re-prompts for the login password on every
# Keychain item (password hash, CA, server cert, content key …) on every launch. Override with
# IDENTITY=- for an ad-hoc build, or IDENTITY= to leave the build unsigned.
IDENTITY ?= Developer ID Application
BUNDLE_ID := me.raddatz.shareparty
APP_ENTITLEMENTS := App/shareparty.entitlements
EXT_ENTITLEMENTS := ShareExtension/ShareExtension.entitlements
# With the Developer ID identity and the provisioning profiles in profiles/ (docs/RELEASE.md), the
# build also gets the keychain access group: secrets live in the data-protection keychain and no build
# ever prompts. Without the profiles it falls back to the plain entitlements and the login keychain.
APP_PROFILE ?= profiles/shareparty.provisionprofile
EXT_PROFILE ?= profiles/ShareExtension.provisionprofile

.PHONY: all generate build strings sign test test-package run clean

all: test build

# Generate shareparty.xcodeproj from project.yml (not in git).
generate:
	xcodegen generate

# Build the app, then sign it so dev builds share the released app's Keychain access. xcodebuild signs
# nothing (so a checkout builds without a provisioning profile); the sign step below applies the
# identity and the App Group entitlements. Unlike the release, dev builds skip the hardened runtime so
# they stay debuggable — the Keychain matches on the designated requirement (identity + bundle id),
# which is unaffected.
build: generate
	xcodebuild -project shareparty.xcodeproj -scheme $(SCHEME) -configuration $(CONFIG) \
		-destination 'platform=macOS' \
		CODE_SIGNING_ALLOWED=NO build
	@$(MAKE) --no-print-directory sign

# Update App/Localizable.xcstrings from the code and fail if a text has no translation.
strings: build
	python3 scripts/strings.py update
	python3 scripts/strings.py check

# Sign the built app inside-out (Sparkle's helpers and framework via scripts/sign-sparkle.sh, other
# embedded frameworks, then the Share Extension with its own entitlements, then the app). Developer
# ID with both profiles present embeds them and uses the *-developer-id entitlements. Skipped when
# IDENTITY is empty.
sign:
	@if [ -z "$(IDENTITY)" ]; then echo "sign: IDENTITY empty — leaving the build unsigned"; exit 0; fi; \
	app=$$(xcodebuild -project shareparty.xcodeproj -scheme $(SCHEME) -configuration $(CONFIG) \
		-showBuildSettings 2>/dev/null | awk '/ BUILT_PRODUCTS_DIR /{d=$$3} / FULL_PRODUCT_NAME /{n=$$3} END{print d"/"n}'); \
	app_ent=$(APP_ENTITLEMENTS); ext_ent=$(EXT_ENTITLEMENTS); \
	case "$(IDENTITY)" in "Developer ID"*) \
		if [ -f "$(APP_PROFILE)" ] && [ -f "$(EXT_PROFILE)" ]; then \
			app_ent=App/shareparty-developer-id.entitlements; \
			ext_ent=ShareExtension/ShareExtension-developer-id.entitlements; \
		else echo "sign: no provisioning profiles in profiles/ — login keychain fallback (docs/RELEASE.md)"; fi;; \
	esac; \
	echo "signing $$app with \"$(IDENTITY)\" ($$app_ent)"; \
	rm -f "$$app/Contents/embedded.provisionprofile" "$$app"/Contents/PlugIns/*.appex/Contents/embedded.provisionprofile; \
	if [ "$$app_ent" != "$(APP_ENTITLEMENTS)" ]; then \
		/bin/cp -f "$(APP_PROFILE)" "$$app/Contents/embedded.provisionprofile"; \
		for appex in "$$app"/Contents/PlugIns/*.appex; do \
			[ -e "$$appex" ] && /bin/cp -f "$(EXT_PROFILE)" "$$appex/Contents/embedded.provisionprofile"; \
		done; \
	fi; \
	scripts/sign-sparkle.sh "$$app" "$(IDENTITY)"; \
	for fw in "$$app"/Contents/Frameworks/*; do \
		case "$$fw" in */Sparkle.framework) continue;; esac; \
		[ -e "$$fw" ] && codesign --force --sign "$(IDENTITY)" "$$fw" || true; \
	done; \
	for appex in "$$app"/Contents/PlugIns/*.appex; do \
		[ -e "$$appex" ] && codesign --force --entitlements "$$ext_ent" --sign "$(IDENTITY)" "$$appex" || true; \
	done; \
	codesign --force --entitlements "$$app_ent" --identifier $(BUNDLE_ID) --sign "$(IDENTITY)" "$$app"; \
	codesign --verify --strict "$$app"; \
	codesign -dvv "$$app" 2>&1 | grep -E '^(Identifier|TeamIdentifier|Authority=Developer ID|Authority=Apple Development|Signature)' || true

# Core and server tests, no app target needed.
test test-package:
	swift test --only-use-versions-from-resolved-file --package-path $(PACKAGE)

# Build and launch the app (opens the menu bar item). Quit any running instance first: `open` only
# re-activates an already-running app, so without this a rebuild would never actually relaunch.
run: build
	@killall shareparty 2>/dev/null && sleep 1 || true; \
	app=$$(xcodebuild -project shareparty.xcodeproj -scheme $(SCHEME) -configuration $(CONFIG) \
		-showBuildSettings 2>/dev/null | awk '/ BUILT_PRODUCTS_DIR /{d=$$3} / FULL_PRODUCT_NAME /{n=$$3} END{print d"/"n}'); \
	echo "launching $$app"; open "$$app"

clean:
	rm -rf shareparty.xcodeproj .build $(PACKAGE)/.build
