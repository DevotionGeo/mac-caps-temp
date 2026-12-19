APP_NAME = MacCapsTemp
VERSION = v1.1.0
BUILD_DIR = build
APP_BUNDLE = $(BUILD_DIR)/$(APP_NAME).app
INSTALL_DIR = /Applications/$(APP_NAME).app

.PHONY: build install dmg zip uninstall clean

build:
	@mkdir -p "$(APP_BUNDLE)/Contents/MacOS"
	clang -fobjc-arc -O2 main.m \
	  -framework Cocoa -framework IOKit -framework Carbon -framework ServiceManagement \
	  -o "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)"
	cp Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	codesign --force --deep --sign - "$(APP_BUNDLE)"

install: build
	-pkill -x $(APP_NAME) 2>/dev/null || true
	@sleep 0.4
	rm -rf "$(INSTALL_DIR)"
	cp -R "$(APP_BUNDLE)" "$(INSTALL_DIR)"
	open "$(INSTALL_DIR)"

dmg: build
	rm -rf "$(BUILD_DIR)/dmg_stage" "$(APP_NAME)-$(VERSION).dmg"
	mkdir -p "$(BUILD_DIR)/dmg_stage"
	cp -R "$(APP_BUNDLE)" "$(BUILD_DIR)/dmg_stage/"
	ln -s /Applications "$(BUILD_DIR)/dmg_stage/Applications"
	hdiutil create -volname "$(APP_NAME)" -srcfolder "$(BUILD_DIR)/dmg_stage" -ov -format UDZO "$(APP_NAME)-$(VERSION).dmg"
	rm -rf "$(BUILD_DIR)/dmg_stage"

zip: build
	rm -f "$(APP_NAME).zip"
	ditto -c -k --sequesterRsrc --keepParent "$(APP_BUNDLE)" "$(APP_NAME).zip"

uninstall:
	-pkill -x $(APP_NAME) 2>/dev/null || true
	rm -rf "$(INSTALL_DIR)"

clean:
	rm -rf "$(BUILD_DIR)" $(APP_NAME)-*.dmg "$(APP_NAME).zip"
