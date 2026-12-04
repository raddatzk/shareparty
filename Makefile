# shareparty. The core/server package tests run without the app; the app is generated with XcodeGen
# and built with xcodebuild.

PACKAGE := Packages/Shareparty
SCHEME := shareparty
CONFIG := Debug

.PHONY: all generate build test test-package run clean

all: test build

# Generate shareparty.xcodeproj from project.yml (not in git).
generate:
	xcodegen generate

# Build the app. Signing is off so a checkout builds without a provisioning profile; a real
# Developer ID build comes through the release pipeline.
build: generate
	xcodebuild -project shareparty.xcodeproj -scheme $(SCHEME) -configuration $(CONFIG) \
		-destination 'platform=macOS' \
		CODE_SIGNING_ALLOWED=NO build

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
