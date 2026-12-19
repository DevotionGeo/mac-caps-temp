# mac-caps-temp

Lightweight Apple Silicon macOS menu bar utility (~12–16 MB RAM, ~0% idle CPU) written in a single Objective-C file (`main.m`).

## What It Does

- **M1 CPU Performance Core Average Temperature:** Reads Apple M1's `pACC MTR Temp Sensor*` HID thermal sensors every 3 seconds and displays the average in the menu bar (e.g. `42.5°C`) with monospaced digits.
- **Toggleable Caps Lock → Escape (`⌘+⇪` for Caps Lock):** Click the temperature in the menu bar to toggle:
  - **ON:** Maps physical `Caps Lock` to `Escape` using macOS's native Modifier Keys (`HIDKeyboardModifierMappingPairs`, leaving any `hidutil` `UserKeyMapping` rules untouched). Pressing `Cmd + Caps Lock` turns Caps Lock **ON**; while Caps Lock is ON, pressing either `Cmd + Caps Lock` or plain `Caps Lock` turns it **OFF** (`Cmd + Option + Esc` Force Quit is untouched).
  - **OFF:** Restores physical `Caps Lock` back to normal Caps Lock and disables the `CGEventTap` completely.

## Privacy & Why macOS Shows a Scary Accessibility Warning

When you grant Accessibility permission, macOS displays a generic system warning (*"Your Mac will not be able to protect your data from MacCapsTemp.app"*) listing everything the Accessibility API could theoretically allow a malicious app to do. macOS shows this same warning for every keyboard/window utility (such as Rectangle, Raycast, or Alfred).

**What `MacCapsTemp.app` actually does:**
- **Zero networking:** No sockets, no HTTP requests, no analytics, no telemetry.
- **Zero file or personal data access:** It only reads/writes your macOS keyboard modifier preferences (`com.apple.keyboard.modifiermapping.*`) when you flip the toggle.
- **Minimal key inspection:** Its `CGEventTap` only checks for `keyCode == 53` (`Escape`) while the toggle is ON, ignores all other keys and mouse events, and disables itself completely when the toggle is OFF.
- **Fully auditable:** The entire app is ~280 lines in `main.m`—you can read every line in two minutes and build it yourself from source below.

## Install

### Option 1: Build from Source (Recommended)

```bash
git clone [https://github.com/DevotionGeo/mac-caps-temp.git](https://github.com/DevotionGeo/mac-caps-temp.git)
cd mac-caps-temp
mkdir -p MacCapsTemp.app/Contents/MacOS
clang -O2 -Wall -fobjc-arc main.m -framework Cocoa -framework IOKit -o MacCapsTemp.app/Contents/MacOS/MacCapsTemp
cp Info.plist MacCapsTemp.app/Contents/Info.plist
codesign --force --deep --sign - MacCapsTemp.app
cp -R MacCapsTemp.app /Applications/MacCapsTemp.app
open /Applications/MacCapsTemp.app
```

### Option 2: Download Release

1. Download `MacCapsTemp-v1.0.1.zip` from [Releases](https://github.com/DevotionGeo/mac-caps-temp/releases).
2. Unzip it and move `MacCapsTemp.app` into `/Applications`.
3. Open `/Applications/MacCapsTemp.app` *(if macOS Gatekeeper warns about an unsigned/ad-hoc app, right-click `MacCapsTemp.app` → **Open**, or run `xattr -dr com.apple.quarantine /Applications/MacCapsTemp.app`)*.

## Granting Accessibility Permission (Step-by-Step)

Accessibility permission is only required for `Cmd + Caps Lock` (the menu bar temperature works without it).

1. Launch `/Applications/MacCapsTemp.app`. A macOS Accessibility prompt will appear (or click the temperature in the menu bar → **⚠️ Grant Accessibility Permission...**).
2. Open **System Settings → Privacy & Security → Accessibility**.
3. Toggle **`MacCapsTemp`** **ON** (if it isn't listed yet, click **+** and select `/Applications/MacCapsTemp.app`).
4. When macOS shows the *"Your Mac will not be able to protect your data"* confirmation sheet, review and click **OK** on each section, then click **Allow System & App Protection Override** and authenticate with Touch ID or your password.
5. Within **1 second**, `MacCapsTemp` automatically detects the permission, hides the warning item in the menu bar, and activates `Cmd + Caps Lock`—no restart needed.

## Auto-Start at Login

- **Recommended:** Open **System Settings → General → Login Items & Extensions**, click **+** under **Open at Login**, and select `/Applications/MacCapsTemp.app`.
- **Or via LaunchAgent:**
  ```bash
  cp com.local.mac-caps-temp.plist ~/Library/LaunchAgents/
  launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.local.mac-caps-temp.plist
  ```
