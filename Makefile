SWIFT ?= swift
XCODEGEN ?= xcodegen
XCODEBUILD ?= xcodebuild
PROJECT := MeetingApp.xcodeproj
SCHEME := MeetingApp
DERIVED_DATA := .build/DerivedData

.PHONY: build test app doctor version clean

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

clean:
	$(SWIFT) package clean
	rm -rf $(DERIVED_DATA) $(PROJECT) Apps/MeetingApp/Info.plist
