# mac-caps-temp

A lightweight, native macOS menu bar utility for Apple Silicon Macs that:

- Displays your **CPU Performance Core average temperature** in the menu bar, with a toggle between decimal (`21.6°C`) and whole-degree (`22°C`) formatting.
- Remaps **Caps Lock → Escape** across all keyboards while keeping **⌘ + Caps Lock** to toggle Caps Lock ON/OFF (and plain **Caps Lock** to turn it OFF when active).
- Restores **Caps Lock → Caps Lock** automatically when toggled off or when you quit the app.
- Includes a built-in **Launch at Login** toggle—no Accessibility permissions, no blue menu bar monitoring icon, and no manual `LaunchAgent` setup required.

## Install

1. Download the latest `MacCapsTemp-*.zip` from [Releases](https://github.com/DevotionGeo/mac-caps-temp/releases) and unzip it.
2. Move `MacCapsTemp.app` to `/Applications`.
3. If macOS Gatekeeper blocks the unsigned app on first launch, run:
   ```bash
   xattr -cr /Applications/MacCapsTemp.app
   ```
4. Open **MacCapsTemp** from `/Applications`. Click the temperature in your menu bar to toggle **Caps Lock → Escape**, **Show Decimal**, or **Launch at Login**.

## Build from Source

```bash
clang -fobjc-arc -O2 main.m \
  -framework Cocoa -framework IOKit -framework Carbon -framework ServiceManagement \
  -o MacCapsTemp
```
