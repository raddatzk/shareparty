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

.PHONY: all generate build sign test test-package run clean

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

# Sign the built app inside-out (embedded frameworks, then the Share Extension with its own
# entitlements, then the app with the App Group entitlement). Skipped when IDENTITY is empty.
sign:
	@if [ -z "$(IDENTITY)" ]; then echo "sign: IDENTITY empty — leaving the build unsigned"; exit 0; fi; \
	app=$$(xcodebuild -project shareparty.xcodeproj -scheme $(SCHEME) -configuration $(CONFIG) \
		-showBuildSettings 2>/dev/null | awk '/ BUILT_PRODUCTS_DIR /{d=$$3} / FULL_PRODUCT_NAME /{n=$$3} END{print d"/"n}'); \
	echo "signing $$app with \"$(IDENTITY)\""; \
	for fw in "$$app"/Contents/Frameworks/*; do \
		[ -e "$$fw" ] && codesign --force --sign "$(IDENTITY)" "$$fw" || true; \
	done; \
	for appex in "$$app"/Contents/PlugIns/*.appex; do \
		[ -e "$$appex" ] && codesign --force --entitlements $(EXT_ENTITLEMENTS) --sign "$(IDENTITY)" "$$appex" || true; \
	done; \
	codesign --force --entitlements $(APP_ENTITLEMENTS) --identifier $(BUNDLE_ID) --sign "$(IDENTITY)" "$$app"; \
	codesign --verify --strict "$$app"; \
	codesign -dvv "$$app" 2>&1 | grep -E '^(Identifier|TeamIdentifier|Authority=Developer ID|Authority=Apple Development|Signature)' || true

# Core and server tests, no app target needed.
test test-package:
	swift test --package-path $(PACKAGE)

# Build and launch the app (opens the menu bar item). Quit any running instance first: `open` only
# re-activates an already-running app, so without this a rebuild would never actually relaunch.
run: build
	@killall shareparty 2>/dev/null && sleep 1 || true; \
	app=$$(xcodebuild -project shareparty.xcodeproj -scheme $(SCHEME) -configuration $(CONFIG) \
		-showBuildSettings 2>/dev/null | awk '/ BUILT_PRODUCTS_DIR /{d=$$3} / FULL_PRODUCT_NAME /{n=$$3} END{print d"/"n}'); \
	echo "launching $$app"; open "$$app"

clean:
	rm -rf shareparty.xcodeproj .build $(PACKAGE)/.build
