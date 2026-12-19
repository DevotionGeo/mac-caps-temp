# mac-caps-temp

Lightweight Apple Silicon macOS menu bar utility (~12–16 MB RAM, ~0% idle CPU) written in a single Objective-C file (`main.m`)—requiring **no Accessibility permissions** and showing **no privacy monitoring icon** in the menu bar.

## What It Does

- **M1 CPU Performance Core Average Temperature:** Reads Apple M1's `pACC MTR Temp Sensor*` HID thermal sensors every 3 seconds and displays the average in the menu bar (e.g. `42.5°C`) with monospaced digits.
- **Toggleable Caps Lock → Escape (`⌘+⇪` for Caps Lock):** Click the temperature in the menu bar to toggle:
  - **ON:** Maps physical `Caps Lock` to `Escape` using macOS's native Modifier Keys (`HIDKeyboardModifierMappingPairs`, leaving any `hidutil` `UserKeyMapping` rules untouched). Pressing `Cmd + Caps Lock` turns Caps Lock **ON**; while Caps Lock is ON, pressing either `Cmd + Caps Lock` or plain `Caps Lock` turns it **OFF** (`Cmd + Option + Esc` Force Quit is untouched).
  - **OFF (or on Quit):** Unregisters the hotkeys and restores physical `Caps Lock` back to normal Caps Lock.
- **Built-in Launch at Login:** Toggle **Launch at Login** directly from the menu bar dropdown (uses macOS's native `SMAppService`, no plist required).
- **Zero special permissions:** Uses macOS's native `RegisterEventHotKey` API instead of `CGEventTap`, so it never monitors general keyboard/mouse input, requires no Accessibility permission, and triggers no menu bar privacy indicator.

## Install

### Option 1: Download Release

1. Download `MacCapsTemp-v1.0.3.zip` from [Releases](https://github.com/DevotionGeo/mac-caps-temp/releases).
2. Unzip it and move `MacCapsTemp.app` into `/Applications`.
3. Open `/Applications/MacCapsTemp.app` *(if macOS Gatekeeper warns about an ad-hoc signed app, right-click `MacCapsTemp.app` → **Open**, or run `xattr -dr com.apple.quarantine /Applications/MacCapsTemp.app`)*.
4. Click the temperature in the menu bar and enable **Launch at Login**.

### Option 2: Build from Source

```bash
git clone [https://github.com/DevotionGeo/mac-caps-temp.git](https://github.com/DevotionGeo/mac-caps-temp.git)
cd mac-caps-temp
mkdir -p MacCapsTemp.app/Contents/MacOS
clang -O2 -Wall -fobjc-arc main.m -framework Cocoa -framework Carbon -framework ServiceManagement -framework IOKit -o MacCapsTemp.app/Contents/MacOS/MacCapsTemp
cp Info.plist MacCapsTemp.app/Contents/Info.plist
codesign --force --deep --sign - MacCapsTemp.app
cp -R MacCapsTemp.app /Applications/MacCapsTemp.app
open /Applications/MacCapsTemp.app
```
