# mac-caps-temp

Lightweight Apple Silicon macOS menu bar utility (~12–16 MB RAM, ~0% idle CPU) written in Objective-C:

- Displays the **Apple M1 CPU Performance Core average temperature** (`pACC MTR Temp Sensor*`) in the menu bar (e.g. `42.5°C`), updated every 3 seconds.
- Provides a menu bar toggle for **Caps Lock → Escape (`⌘+⇪` for Caps Lock)** that updates macOS's native Modifier Keys live without touching `hidutil` `UserKeyMapping` rules:
  - **Toggle ON:** Caps Lock acts as Escape; `Cmd + Caps Lock` turns Caps Lock ON; either `Cmd + Caps Lock` or plain `Caps Lock` turns Caps Lock OFF (`Cmd + Option + Esc` Force Quit is untouched).
  - **Toggle OFF:** Restores Caps Lock to normal Caps Lock and disables the `CGEventTap`.

## Build & Install

```bash
mkdir -p MacCapsTemp.app/Contents/MacOS
clang -O2 -Wall -fobjc-arc main.m -framework Cocoa -framework IOKit -o MacCapsTemp.app/Contents/MacOS/MacCapsTemp
cp Info.plist MacCapsTemp.app/Contents/Info.plist
codesign --force --deep --sign - MacCapsTemp.app
cp -R MacCapsTemp.app /Applications/MacCapsTemp.app
open /Applications/MacCapsTemp.app
```

Grant **Accessibility** permission to `/Applications/MacCapsTemp.app` in **System Settings → Privacy & Security → Accessibility**, then reopen the app.

## Auto-Start at Login

```bash
cp com.local.mac-caps-temp.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.local.mac-caps-temp.plist
```
