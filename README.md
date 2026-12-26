# TrackpadMini

[![CI](https://github.com/zGuanZhe/TrackpadMini/actions/workflows/ci.yml/badge.svg)](https://github.com/zGuanZhe/TrackpadMini/actions/workflows/ci.yml)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B%20(Liquid%20Glass%2026%2B)-000000?logo=apple)](https://github.com/zGuanZhe/TrackpadMini/releases)
[![Swift](https://img.shields.io/badge/Swift-Pure%20Native-F05138?logo=swift&logoColor=white)](Sources/)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

English | [简体中文](README.zh-CN.md)

**TrackpadMini** is a minimalist, headless, zero-dependency macOS trackpad gesture daemon written in pure Swift.

No Dock icon, no menu bar clutter, no Electron, no external packages. It adds **8 high-frequency window & tab gestures** directly in-process—including a native macOS 26+ **Liquid Glass directional mini-Dock switcher** that reopens `Cmd+W`-closed apps while strictly isolating fullscreen Spaces, plus surgical 3-finger scroll suppression that never interferes with native macOS 2-finger scrolling or 4-finger Spaces / Mission Control gestures.

## Gestures

| Gesture | Scope | Action |
|---|---|---|
| **3-finger swipe down** (`swipe.3.down`) | Global | Send `Cmd + W` (smart close current tab or window) |
| **3-finger swipe up** (`swipe.3.up`) | Global | Reopen closed tab (`Cmd + Shift + T`, switches back within 30s if focus moved) or reopen the last `Cmd + W`-closed app window |
| **3-finger swipe left / right** (`swipe.3.left` / `swipe.3.right`) | Desktop Space | Cycle non-fullscreen windows **and** `Cmd + W`-closed running apps on the current Space with a `0.5s` native Liquid Glass directional icon strip (never leaks into fullscreen or other Spaces) |
| **3-finger swipe left / right** (`swipe.3.left` / `swipe.3.right`) | Fullscreen Browser | Switch next / previous browser tab (`Ctrl + Tab` / `Ctrl + Shift + Tab`) |
| **2-finger vertical opposite pinch** (`pinch.2.vertical.quit`) | Global | Thumb sliding **up** + index finger sliding **down** → send `Cmd + Q` to quit the frontmost app (1s cooldown; protects Finder/Dock/system UI; immune to 2-finger scroll & diagonal zoom) |
| **4-finger tap** (`tap.4`) | Browsers | Send `Cmd + R` to reload the active tab (supports tap or click) |
| **5-finger pinch out / in** (`pinch.5.out` / `pinch.5.in`) | Global | Enter / exit fullscreen (`AXFullScreen`, falling back to `Ctrl + Cmd + F`) |

## Highlights

- **Ultra-Lightweight & 100% Offline**: Pure Swift + Apple system frameworks, zero third-party dependencies, zero network calls, zero telemetry (~300 KB binary, minimal idle CPU & memory).
- **Dock-Matched Liquid Glass Switcher HUD**: On macOS 26+, renders an icon-only `NSGlassEffectView (.clear)` pill hovering just above the Dock for `0.5s`, keeping stable left/right app order and softly dimming `Cmd + W`-closed apps so you always know what sits left and right without stealing focus or mouse clicks (gracefully falls back to `NSVisualEffectView` on macOS 14–15).
- **Strict Space & Fullscreen Isolation**: Uses CoreGraphics Space APIs (`CGSCopySpacesForWindows` / `CGSSpaceGetType`) to separate fullscreen Spaces (`type == 4`) and other Desktop Spaces from truly `Cmd + W`-closed apps.
- **Surgical 3-Finger Scroll Suppression**: Dedicated high-priority `CGEventTap` on `.scrollWheel` only. Arms strictly for 3-finger touches and disarms the instant a 4th finger approaches, keeping macOS native 4-finger gestures 100% lag-free.
- **Resilient Boot & Sleep/Wake Lifecycle**: Auto-attaches built-in and external Magic Trackpads, retries HID attach on cold boot, re-attaches after sleep/wake, enforces single-instance launch, and hot-detects Accessibility approval without restarting.

## Architecture

```mermaid
flowchart LR
    MT["MultitouchSupport.framework<br/>Built-in & Magic Trackpad"] --> ENG["MultitouchEngine"]
    ENG --> REC["GestureRecognizer<br/>Pure Swift · Palm & Drop Filter"]
    ENG --> SUP["ScrollSuppressor<br/>CGEventTap (.scrollWheel only)"]
    REC --> ACT["ActionExecutor<br/>AXUIElement · CGS Spaces · CGEvent"]
    ACT --> HUD["SwitcherHUD<br/>Liquid Glass Mini Capsule (0.5s)"]
```

## Requirements

- **macOS 14.0+** (Apple Silicon & Intel Universal; Liquid Glass HUD requires **macOS 26.0+**, verified on macOS 27.3)
- **Xcode Command Line Tools** (`xcode-select --install`) when building from source
- Built-in MacBook trackpad or external Apple Magic Trackpad

## Installation

### Option 1: Build from Source (Recommended)

```bash
git clone https://github.com/zGuanZhe/TrackpadMini.git
cd TrackpadMini

# 1. Run gesture recognizer unit tests
./scripts/test.sh

# 2. Build, sign, and install to ~/Applications/TrackpadMini.app
./scripts/build.sh

# 3. Install & start user LaunchAgent (starts automatically on login)
./scripts/install-agent.sh
```

### Option 2: Download Prebuilt Release

Download `TrackpadMini-vX.Y.Z-macos-universal.zip` from [GitHub Releases](https://github.com/zGuanZhe/TrackpadMini/releases), move `TrackpadMini.app` to `~/Applications/`, remove quarantine if needed (`xattr -dr com.apple.quarantine ~/Applications/TrackpadMini.app`), and launch it or run `./scripts/install-agent.sh`.

### Grant Accessibility Permission

On first launch, macOS will prompt for Accessibility access. Enable **TrackpadMini** in:

**System Settings → Privacy & Security → Accessibility**

TrackpadMini detects the permission grant automatically—no restart required.

### Persistent Local Signing (Preserve Accessibility Across Rebuilds)

By default, `./scripts/build.sh` uses ad-hoc signing (`-`), which can reset Accessibility trust after rebuilding. If you create a local self-signed Code Signing certificate in Keychain Access (marked **Always Trust**), point `TrackpadMini` to it via `SIGN_ID` or an untracked `.sign-identity` file:

```bash
echo "Your Local Dev Cert" > .sign-identity
./scripts/build.sh
```

### Recommended macOS Trackpad Settings

- Disable **Three-finger drag** and **Look up & data detectors (Tap with three fingers)** in macOS Accessibility / Trackpad settings to avoid conflicts with 3-finger swipes.
- If you use 5-finger pinch for fullscreen, consider disabling **Launchpad** and **Show Desktop** in **System Settings → Trackpad → More Gestures**.

## Project Layout

```text
TrackpadMini/
├── .github/workflows/ci.yml        # Automated unit tests + universal build CI
├── Resources/
│   ├── AppIcon.icns                # Generated dark Liquid Glass trackpad icon
│   └── Info.plist                  # Headless bundle metadata (LSUIElement=true)
├── Sources/
│   ├── CMultitouch.h               # Private MultitouchSupport C bridging header
│   ├── Logger.swift                # Rolling file logger (~/Library/Logs/TrackpadMini.log)
│   ├── GestureRecognizer.swift     # Pure Swift gesture state machine (unit-tested)
│   ├── ScrollSuppressor.swift      # Surgical 3-finger CGEventTap scroll filter
│   ├── SwitcherHUD.swift           # Native Liquid Glass directional icon strip
│   ├── ActionExecutor.swift        # Space-isolated switcher, Cmd+W reopen, Cmd+Q, fullscreen
│   ├── MultitouchEngine.swift      # Multitouch device attach/wake lifecycle
│   └── main.swift                  # AppDelegate, single-instance guard, boot recovery
├── Tests/
│   └── GestureRecognizerTests.swift # 12 deterministic gesture & anti-misfire unit tests
└── scripts/
    ├── test.sh                     # Compile & run standalone Swift unit tests
    ├── build.sh                    # Build, sign & install (--no-install, --universal)
    ├── install-agent.sh            # Register & start user LaunchAgent
    ├── uninstall.sh                # Stop LaunchAgent, reset TCC, remove app & logs
    ├── release.sh                  # Package universal release zip + SHA256
    └── make_icon.swift             # Procedural macOS AppIcon.icns generator
```

## Logs & Uninstall

```bash
# Watch live gesture logs (auto-truncates above 512 KB on startup)
tail -f ~/Library/Logs/TrackpadMini.log

# Complete removal (LaunchAgent, Accessibility entry, app bundle, logs)
./scripts/uninstall.sh
```

## Notes on Private APIs

TrackpadMini reads raw multitouch frames via Apple's private `/System/Library/PrivateFrameworks/MultitouchSupport.framework` and queries Space metadata via CoreGraphics private symbols (`CGSCopySpacesForWindows` / `CGSSpaceGetType`). SIP can remain **enabled**, and App Sandbox must remain disabled. Because private macOS APIs are used, future major macOS releases may require adjustments.

## License

[MIT](LICENSE)
