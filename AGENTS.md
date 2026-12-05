# wxShot+

Lightweight pure-AppKit macOS screenshot & in-place translation tool forked from `ntfstool/wxShot`.

## Build and verify
- `./scripts/run_overlay_tests.sh` runs all 42 property, unit & `--ocr-worker` subprocess tests.
- `./scripts/build.sh` builds `dist/wxShot+.app` (~1.1 MB, single-module WMO `-Osize`).
- `./scripts/build.sh --dmg` also creates `dist/wxShot+.dmg`.
- `./scripts/build.sh --sign "<Certificate Name>" --dmg` signs with a persistent local/Developer ID certificate so Screen Recording permissions persist across updates.

## Product rules
- Zero telemetry, zero update pings, zero disk persistence for screenshots/translations.
- Default shortcut `⌥A`. Only Screen Recording permission is required (never invoke ScreenCaptureKit while ungranted).
- Apple Vision OCR runs in an isolated, self-healing `--ocr-worker` subprocess over in-memory anonymous pipes (auto-exits after 45s idle).
- Keep the editor toolbar concise: `···` more menu at the front (holding Settings & secondary tools), core tools in the middle, save/pin/share/cancel/confirm on the right.
