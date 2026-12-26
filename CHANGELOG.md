# Changelog

All notable changes to **TrackpadMini** are documented in this file.

## [1.0.0] - 2026-12-26

### Added
- **8 native multitouch trackpad gestures** with zero third-party dependencies:
  - 3-finger swipe down (`Cmd+W` smart close) & swipe up (`Cmd+Shift+T` / reopen last closed app window).
  - 3-finger swipe left/right for current-space window switching, including automatic reopening of `Cmd+W`-closed running apps on the current desktop, and browser tab switching (`Ctrl+Tab` / `Ctrl+Shift+Tab`) when inside a fullscreen browser.
  - 2-finger opposite vertical pinch (thumb sliding up + index sliding down) to quit the frontmost app (`Cmd+Q`), with 1-second cooldown and system-app protection (Finder/Dock/loginwindow).
  - 4-finger tap in browsers to reload the active tab (`Cmd+R`).
  - 5-finger pinch out / in to enter or exit full-screen (`AXFullScreen` with `Ctrl+Cmd+F` fallback).
- **Native macOS 26+ Liquid Glass Directional Switcher HUD**: compact icon-only `.clear` glass capsule floating just above the Dock for `0.5s`, showing stable left/right app order and dimmed `Cmd+W`-closed apps without stealing focus or mouse clicks (with `NSVisualEffectView` fallback on macOS 14–15).
- **Strict Space & Fullscreen Isolation**: uses CoreGraphics Space APIs (`CGSCopySpacesForWindows` / `CGSSpaceGetType`) so fullscreen apps and windows on other Spaces never leak into current-desktop switching.
- **Surgical 3-Finger Scroll Suppression**: dedicated high-priority `CGEventTap` on `.scrollWheel` that arms only for 3-finger touches and disarms immediately when a 4th finger approaches, preserving native 2-finger scrolling and 4-finger Spaces/Mission Control gestures.
- **Modular Swift Architecture, Unit Tests, Custom Icon & CI**: split into 7 focused modules under `Sources/`, 12 deterministic unit tests for `GestureRecognizer`, procedural `AppIcon.icns`, universal binary build/release scripts, and GitHub Actions CI.
