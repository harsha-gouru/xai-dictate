APP       := xAIDictate
BUNDLE    := build/$(APP).app
BIN       := $(BUNDLE)/Contents/MacOS/$(APP)
PLIST     := $(BUNDLE)/Contents/Info.plist
SRC       := Sources/main.swift
SWIFT     := /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc
# Stable TCC identity — without this, every rebuild re-prompts Input Monitoring
# + Accessibility because TCC tracks grants by cdhash when ad-hoc signed.
#
# Default = ad-hoc signing ("-"). Works for personal builds. macOS may re-prompt
# for permissions after rebuilds because TCC tracks ad-hoc-signed apps by cdhash.
#
# For a stable identity (no re-prompts), set your own Apple Developer cert:
#   make build SIGN_ID="Apple Development: Your Name (TEAMID12345)"
# Find your identity with:
#   security find-identity -v -p codesigning | grep "Apple Development"
SIGN_ID   ?= -
BUNDLE_ID ?= com.example.xaidictate

.PHONY: all build clean install run reset-tcc

all: build

build: $(BIN) $(PLIST)
	@codesign --force --deep --options runtime --entitlements xAIDictate.entitlements --sign "$(SIGN_ID)" $(BUNDLE)
	@codesign -dv $(BUNDLE) 2>&1 | grep -E "Authority|Identifier" | head -3
	@echo "built: $(BUNDLE)"

reset-tcc:
	tccutil reset All $(BUNDLE_ID)
	@echo "TCC reset for $(BUNDLE_ID) — next launch will re-prompt"

$(BIN): $(SRC) | bundle-dirs
	$(SWIFT) -O \
		-sdk /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk \
		-framework Cocoa -framework AVFoundation -framework Carbon -framework Speech \
		$(SRC) -o $(BIN)

$(PLIST): Info.plist | bundle-dirs
	cp Info.plist $(PLIST)

bundle-dirs:
	@mkdir -p $(BUNDLE)/Contents/MacOS

run: build
	open $(BUNDLE)

install: build
	rm -rf /Applications/$(APP).app
	cp -R $(BUNDLE) /Applications/
	@echo "installed to /Applications/$(APP).app"

clean:
	rm -rf build
