SWIFT ?= swift
XCODEGEN ?= xcodegen
XCODEBUILD ?= xcodebuild
PROJECT := MeetingApp.xcodeproj
SCHEME := MeetingApp
DERIVED_DATA := .build/DerivedData

.PHONY: build test app doctor version install-cli clean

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

install-cli:
	$(SWIFT) build -c release
	install -d "$(HOME)/bin"
	install -m 0755 "$$($(SWIFT) build -c release --show-bin-path)/meet" "$(HOME)/bin/meet"

clean:
	$(SWIFT) package clean
	rm -rf $(DERIVED_DATA) $(PROJECT) Apps/MeetingApp/Info.plist
