.PHONY: build run install clean bundle debug-bundle help

APP_NAME      = RealtimeTranslating
BUNDLE_ID     = com.leslie.RealtimeTranslating
DISPLAY_NAME  = Realtime Translating
VERSION       = 0.1.0
CONFIG       ?= release
BUILD_DIR     = .build/$(CONFIG)
BUNDLE_DIR    = $(BUILD_DIR)/$(APP_NAME).app
INSTALL_DIR   = /Applications
INSTALL_APP   = $(INSTALL_DIR)/$(APP_NAME).app
ENTITLEMENTS  = Sources/$(APP_NAME)/$(APP_NAME).entitlements

# Optional code-signing identity. Leave empty for ad-hoc signing.
#   make bundle SIGN_ID="Developer ID Application: Your Name (TEAMID)"
SIGN_ID      ?=

help:
	@echo "Targets:"
	@echo "  build         - swift build ($(CONFIG))"
	@echo "  run           - build then run binary directly (skips bundle)"
	@echo "  bundle        - produce a signed .app bundle at $(BUNDLE_DIR)"
	@echo "  debug-bundle  - same as bundle but debug config"
	@echo "  install       - bundle then copy into $(INSTALL_DIR)"
	@echo "  clean         - swift package clean"

build:
	swift build -c $(CONFIG)

run: build
	$(BUILD_DIR)/$(APP_NAME)

bundle: build
	@echo "==> Assembling $(BUNDLE_DIR)"
	rm -rf "$(BUNDLE_DIR)"
	mkdir -p "$(BUNDLE_DIR)/Contents/MacOS"
	mkdir -p "$(BUNDLE_DIR)/Contents/Resources"
	cp "$(BUILD_DIR)/$(APP_NAME)" "$(BUNDLE_DIR)/Contents/MacOS/$(APP_NAME)"
	@echo "==> Writing Info.plist"
	@/usr/libexec/PlistBuddy -c "Clear dict" "$(BUNDLE_DIR)/Contents/Info.plist" >/dev/null 2>&1 || true
	@/usr/libexec/PlistBuddy \
	  -c "Add :CFBundleName string $(APP_NAME)" \
	  -c "Add :CFBundleDisplayName string $(DISPLAY_NAME)" \
	  -c "Add :CFBundleIdentifier string $(BUNDLE_ID)" \
	  -c "Add :CFBundleVersion string $(VERSION)" \
	  -c "Add :CFBundleShortVersionString string $(VERSION)" \
	  -c "Add :CFBundleExecutable string $(APP_NAME)" \
	  -c "Add :CFBundlePackageType string APPL" \
	  -c "Add :LSMinimumSystemVersion string 14.0" \
	  -c "Add :NSHighResolutionCapable bool YES" \
	  -c "Add :NSMicrophoneUsageDescription string Realtime Translating listens to your microphone to transcribe speech for translation." \
	  -c "Add :NSSpeechRecognitionUsageDescription string Realtime Translating transcribes your speech on-device before translating it." \
	  -c "Add :NSScreenCaptureUsageDescription string Realtime Translating captures system audio (e.g. Zoom / Google Meet / WeCom) so it can transcribe what other meeting participants say." \
	  "$(BUNDLE_DIR)/Contents/Info.plist"
	@echo "==> Signing (with entitlements: $(ENTITLEMENTS))"
ifeq ($(strip $(SIGN_ID)),)
	codesign --force --deep --options runtime \
	  --identifier "$(BUNDLE_ID)" \
	  --entitlements "$(ENTITLEMENTS)" \
	  --sign - "$(BUNDLE_DIR)"
else
	codesign --force --deep --options runtime \
	  --identifier "$(BUNDLE_ID)" \
	  --entitlements "$(ENTITLEMENTS)" \
	  --sign "$(SIGN_ID)" "$(BUNDLE_DIR)"
endif
	@echo "==> Done: $(BUNDLE_DIR)"

debug-bundle:
	$(MAKE) bundle CONFIG=debug

install: bundle
	@echo "==> Killing any running instance"
	@pkill -9 -f "$(APP_NAME)" 2>/dev/null || true
	@sleep 1
	@echo "==> Removing previous install at $(INSTALL_APP)"
	rm -rf "$(INSTALL_APP)"
	@echo "==> Copying fresh bundle"
	cp -R "$(BUNDLE_DIR)" "$(INSTALL_APP)"
	@echo "==> Clearing quarantine"
	@xattr -dr com.apple.quarantine "$(INSTALL_APP)" 2>/dev/null || true
	@echo "==> Resetting TCC (mic + speech)"
	@tccutil reset Microphone "$(BUNDLE_ID)" 2>/dev/null || true
	@tccutil reset SpeechRecognition "$(BUNDLE_ID)" 2>/dev/null || true
	@echo "==> Verifying signature"
	@codesign -dv "$(INSTALL_APP)" 2>&1 | grep -E "Identifier|flags|Signature"
	@codesign -d --entitlements - "$(INSTALL_APP)" 2>&1 | grep -E "audio-input|network" || echo "  WARNING: expected entitlements missing"
	@echo "==> Installed. Launch with: open '$(INSTALL_APP)'"

clean:
	swift package clean
	rm -rf .build
