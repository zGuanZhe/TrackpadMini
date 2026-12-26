# Contributing to TrackpadMini

Contributions, bug reports, and focused pull requests are welcome.

## Design Philosophy

TrackpadMini intentionally stays **small, headless, and zero-dependency**:
- Pure Swift + system frameworks only (no external packages, no Electron, no menu bar bloat).
- Every gesture must coexist cleanly with native macOS 2-finger scrolling, diagonal pinch-to-zoom, and 4-finger Spaces / Mission Control gestures.
- Keep `Sources/GestureRecognizer.swift` pure Swift (no AppKit / CoreGraphics imports) so gesture math remains fast and deterministically unit-tested.

## Development Workflow

```bash
# Run gesture recognizer unit tests
./scripts/test.sh

# Build & install locally (ad-hoc or using .sign-identity)
./scripts/build.sh

# Reload LaunchAgent
./scripts/install-agent.sh

# Watch live gesture logs
tail -f ~/Library/Logs/TrackpadMini.log
```

## Pull Request Checklist

- Run `./scripts/test.sh` and add unit tests in `Tests/GestureRecognizerTests.swift` for any new gesture or threshold change.
- Verify `./scripts/build.sh --no-install` compiles cleanly with zero warnings.
- Avoid introducing network calls, telemetry, or hardcoded user paths.
