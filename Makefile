ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BUILD_DIR := $(ROOT)/build
DERIVED := $(BUILD_DIR)/DerivedData
SCHEME := Jarvis
APP := $(DERIVED)/Build/Products/Debug/Jarvis.app
# Ad-hoc in xcodebuild (self-signed "Jarvis Dev" is CSSMERR_TP_NOT_TRUSTED, so Xcode
# will not treat it as valid). scripts/codesign-jarvis.sh then applies Jarvis Dev.
SIGN_ARGS := CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES

.PHONY: gen sign build test run doctor cli ax-spike clean

gen:
	cd "$(ROOT)" && xcodegen generate

sign:
	"$(ROOT)/scripts/make-signing-cert.sh"

build: gen
	@if ! security find-identity -p codesigning 2>/dev/null | grep -F 'Jarvis Dev' >/dev/null; then \
		echo "warning: 'Jarvis Dev' identity missing; TCC/Keychain will reset each rebuild. Run: make sign"; \
	fi
	xcodebuild -project "$(ROOT)/Jarvis.xcodeproj" -scheme $(SCHEME) -configuration Debug \
		-derivedDataPath "$(DERIVED)" \
		$(SIGN_ARGS) \
		ONLY_ACTIVE_ARCH=YES \
		build
	"$(ROOT)/scripts/codesign-jarvis.sh" "$(APP)"

test:
	swift test --package-path "$(ROOT)/Packages/JarvisCore" --disable-sandbox

cli:
	swift run --package-path "$(ROOT)/Packages/JarvisCore" --disable-sandbox jarvis-cli $(ARGS)

ax-spike: gen
	xcodebuild -project "$(ROOT)/Jarvis.xcodeproj" -scheme JarvisAXSpike -configuration Debug \
		-derivedDataPath "$(DERIVED)" \
		CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES \
		ONLY_ACTIVE_ARCH=YES build
	"$(DERIVED)/Build/Products/Debug/jarvis-ax-spike"

run: build
	open "$(APP)"

doctor:
	"$(ROOT)/scripts/doctor.sh"

clean:
	rm -rf "$(BUILD_DIR)" "$(ROOT)/Jarvis.xcodeproj" "$(ROOT)/Packages/JarvisCore/.build"
