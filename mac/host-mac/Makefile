# Builds DisplayBridge.app: a windowless bundle so macOS permissions attach to a stable, signed app.
# Signing identity, first found: $(SIGN_ID) → "DisplayBridge Local" → any "Apple Development" → ad-hoc.

APP      := build/DisplayBridge.app
BIN      := .build/release/displaybridge
SIGN_ID  ?= $(shell security find-identity -p codesigning | grep -q '"DisplayBridge Local"' && echo "DisplayBridge Local" || \
              security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -1)

.PHONY: all clean
all: $(APP)

$(BIN): Package.swift $(shell find Sources -type f)
	swift build -c release

$(APP): $(BIN) Resources/Info.plist ../assets/AppIcon.icns
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp $(BIN) $(APP)/Contents/MacOS/displaybridge
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	mkdir -p $(APP)/Contents/Resources
	cp ../assets/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	@if [ -n "$(SIGN_ID)" ]; then \
		echo "signing with: $(SIGN_ID)"; \
		codesign --force --sign "$(SIGN_ID)" $(APP); \
	else \
		echo "WARNING: no signing certificate, signing ad hoc. macOS will forget permissions on every rebuild; run ../scripts/make-signing-cert.sh to fix."; \
		codesign --force --sign - $(APP); \
	fi
	@echo "built $(APP)"

clean:
	rm -rf .build build
