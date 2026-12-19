# mac-caps-temp

An ultra-lightweight, native macOS menu bar utility for Apple Silicon Macs (~10 MB RAM, zero permissions, no blue privacy icon).

## Features

- **Menu Bar Temperature:** Live Apple Silicon sensor readout with a Settings dialog (`⌘,`) to choose:
  - **°C / °F** unit and **decimal (`21.6°C`) vs. whole-degree (`22°C`)** formatting
  - **Sensor source:** Performance Cores (Avg), Efficiency Cores (Avg), GPU (Avg), or Hottest Sensor (Peak), plus a live on-demand breakdown in the dropdown
  - **Polling interval:** `1s`, `2s`, `5s`, or `10s` (with macOS timer coalescing)
  - **Color tint** (amber ≥ 75°C, red ≥ 90°C), **Hot warning** (`▲` at ≥ 90°C with 85°C hysteresis, ON by default), and optional **thermometer icon**
- **Permission-Free Caps Lock → Escape:**
  - Remaps **Caps Lock → Escape** across all keyboards (including hot-plugged USB/Bluetooth keyboards and after sleep/wake)
  - **⌘ + Caps Lock** toggles Caps Lock ON/OFF; plain **Caps Lock** turns it OFF when active
  - Optional **`⇪` indicator** in the menu bar whenever Caps Lock is ON
  - Automatically restores **Caps Lock → Caps Lock** when toggled off or when you quit the app
- **Built-in Launch at Login:** Managed natively via `SMAppService` (macOS 13+).

## Install

### Option 1: One-Line Terminal Install (Recommended — Zero Gatekeeper Prompt, No Dev Tools Needed)

Downloads the latest prebuilt app directly into `/Applications` without browser quarantine:

```bash
curl -fsSL [https://github.com/DevotionGeo/mac-caps-temp/releases/latest/download/MacCapsTemp.zip](https://github.com/DevotionGeo/mac-caps-temp/releases/latest/download/MacCapsTemp.zip) -o /tmp/MacCapsTemp.zip && rm -rf /Applications/MacCapsTemp.app && ditto -xk /tmp/MacCapsTemp.zip /Applications && rm -f /tmp/MacCapsTemp.zip && open /Applications/MacCapsTemp.app
```

### Option 2: Drag-and-Drop `.dmg`

1. Download the latest `MacCapsTemp-*.dmg` from [Releases](https://github.com/DevotionGeo/mac-caps-temp/releases).
2. Open the `.dmg` and drag **MacCapsTemp.app** onto the **Applications** shortcut.
3. Because the app is ad-hoc signed rather than Apple-notarized, clear the browser quarantine flag once:
   ```bash
   xattr -cr /Applications/MacCapsTemp.app
   ```
4. Open **MacCapsTemp** from `/Applications`.

### Option 3: Build from Source (`Makefile`)

Requires Xcode Command Line Tools (`xcode-select --install`):

```bash
git clone [https://github.com/DevotionGeo/mac-caps-temp.git](https://github.com/DevotionGeo/mac-caps-temp.git)
cd mac-caps-temp
make install
```

To uninstall later: `make uninstall` (or quit the app and delete `/Applications/MacCapsTemp.app`).
