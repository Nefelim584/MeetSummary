SWIFT ?= swift
XCODEGEN ?= xcodegen
XCODEBUILD ?= xcodebuild
PROJECT := MeetingApp.xcodeproj
SCHEME := MeetingApp
DERIVED_DATA := .build/DerivedData
APP_REQUIREMENTS := Scripts/MeetingApp.requirements
APP_INSTALL_DIR ?= /Applications
BUILD_APP := $(DERIVED_DATA)/Build/Products/Debug/MeetSummary.app
INSTALLED_APP := $(APP_INSTALL_DIR)/MeetSummary.app
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.PHONY: build test app install-app doctor version install-cli reset-permissions release verify-release smoke-release clean

build:
	$(SWIFT) build

test:
	$(SWIFT) test

doctor:
	$(SWIFT) run meet doctor

version:
	$(SWIFT) run meet version

app:
	$(XCODEGEN) generate --spec project.yml
	$(XCODEBUILD) -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-derivedDataPath $(DERIVED_DATA) build
	/usr/bin/codesign --force --sign - --requirements $(APP_REQUIREMENTS) \
		--timestamp=none --preserve-metadata=entitlements,flags \
		"$(BUILD_APP)"
	+$(MAKE) --no-print-directory install-app

install-app:
	@test -d "$(BUILD_APP)" || { \
		echo "error: $(BUILD_APP) not found; run 'make app' first." >&2; \
		exit 1; \
	}
	mkdir -p "$(APP_INSTALL_DIR)"
	rm -rf "$(INSTALLED_APP)"
	ditto "$(BUILD_APP)" "$(INSTALLED_APP)"
	-xattr -dr com.apple.quarantine "$(INSTALLED_APP)"
	/usr/bin/codesign --verify --deep --strict "$(INSTALLED_APP)"
	$(LSREGISTER) -f "$(INSTALLED_APP)"
	@echo "Installed $(INSTALLED_APP)"
	@if pgrep -f "$(INSTALLED_APP)/Contents/MacOS/MeetSummary" >/dev/null; then \
		echo "warning: MeetSummary is running from the previous build; quit and reopen it to use the update." >&2; \
	fi

release:
	Scripts/package.sh

verify-release:
	Scripts/verify-release.sh

smoke-release:
	Scripts/smoke-release.sh

install-cli:
	$(SWIFT) build -c release
	install -d "$(HOME)/bin"
	install -m 0755 "$$($(SWIFT) build -c release --show-bin-path)/meet" "$(HOME)/bin/meet"

reset-permissions:
	-tccutil reset Microphone com.nefelim584.MeetSummary
	-tccutil reset AudioCapture com.nefelim584.MeetSummary
	-tccutil reset ScreenCapture com.nefelim584.MeetSummary

clean:
	$(SWIFT) package clean
	rm -rf $(DERIVED_DATA) $(PROJECT) Apps/MeetingApp/Info.plist
