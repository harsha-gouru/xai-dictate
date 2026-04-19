APP       := xAIDictate
BUNDLE    := build/$(APP).app
BIN       := $(BUNDLE)/Contents/MacOS/$(APP)
PLIST     := $(BUNDLE)/Contents/Info.plist
SRC       := Sources/main.swift
SWIFT     := /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc
# Stable TCC identity — without this, every rebuild re-prompts Input Monitoring
# + Accessibility because TCC tracks grants by cdhash when ad-hoc signed.
SIGN_ID   := Apple Development: Sri Harsha Gouru (2QP2F46W6N)
BUNDLE_ID := com.sriharsha.xaidictate

.PHONY: all build clean install run reset-tcc

all: build

build: $(BIN) $(PLIST)
	@codesign --force --deep --options runtime --sign "$(SIGN_ID)" $(BUNDLE)
	@codesign -dv $(BUNDLE) 2>&1 | grep -E "Authority|Identifier" | head -3
	@echo "built: $(BUNDLE)"

reset-tcc:
	tccutil reset All $(BUNDLE_ID)
	@echo "TCC reset for $(BUNDLE_ID) — next launch will re-prompt"

$(BIN): $(SRC) | bundle-dirs
	$(SWIFT) -O \
		-sdk /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk \
		-framework Cocoa -framework AVFoundation -framework Carbon \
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
