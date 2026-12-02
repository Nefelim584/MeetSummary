SWIFT ?= swift
XCODEGEN ?= xcodegen
XCODEBUILD ?= xcodebuild
PROJECT := MeetingApp.xcodeproj
SCHEME := MeetingApp
DERIVED_DATA := .build/DerivedData
APP_REQUIREMENTS := Scripts/MeetingApp.requirements

.PHONY: build test app doctor version install-cli reset-permissions release verify-release smoke-release clean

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
		"$(DERIVED_DATA)/Build/Products/Debug/MeetSummary.app"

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
