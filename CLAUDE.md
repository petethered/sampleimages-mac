# mac/CLAUDE.md

The Capture menu-bar app: Swift 6, SwiftUI `MenuBarExtra`, macOS 14+, Apple silicon. Plan: `docs/plans/2026-12-14-capture-mac.md`. Spec: §6.2 of `docs/specs/2026-12-14-capture-design.md`.

## Layout

- `Package.swift`: SwiftPM only, with no `.xcodeproj`. Three targets:
  - `CaptureCore` (library): all the logic, behind small protocols so tests can swap in fakes.
  - `Capture` (executable): the thin SwiftUI shell.
  - `CaptureCoreTests` (Swift Testing).
- `Resources/Info.plist`: bundle id `com.meezer.capturesampleimages`, `LSUIElement` (no Dock icon). `__VERSION__`/`__BUILD__` are filled in by `bin/build.sh`.
- `Resources/Capture.entitlements`: Apple Events only (browser page addresses).
- `bin/lib.sh`: shared colored output and the SUMMARY block.

## Commands (from `mac/`)

```sh
bin/check.sh                     # swift build + swift test → SUMMARY block
bin/check.sh --filter APIClient  # one suite
bin/build.sh                     # release build → build/Capture.app, signed
bin/build.sh --install           # + replace /Applications/Capture.app and launch it
```

## Rules

- **Always build signed** with `Developer ID Application: MEEZER LLC (9D9QLD669R)`, including dev builds. macOS ties the Keychain token and the Screen Recording / Automation permissions to the code signature. An ad-hoc build would re-prompt and lose the token on every rebuild. Notarization, Sparkle and the dmg are Plan 4.
- No third-party dependencies (SwiftPM resource bundles don't load from a hand-assembled `.app`).
- Swift 6 language mode. UI and pasteboard code is `@MainActor`; Vision and file I/O stay off the main actor.
- Never log the device token, OCR text, window titles or URLs. Use `os.Logger` (subsystem `com.meezer.capturesampleimages`) with `privacy: .private` for anything user-derived.
- Never move, rename, modify or delete files in the user's screenshot folder.

## Where data lives

- Settings: `UserDefaults` (domain `com.meezer.capturesampleimages`). The `apiBase` key overrides the API host for development: `defaults write com.meezer.capturesampleimages apiBase http://…`.
- Captures, thumbnails and the upload queue: `~/Library/Application Support/Capture/`.
- Device token: login Keychain, service `com.meezer.capturesampleimages`, account `deviceToken`.

## Testing against the live API

Use **test@example.com** (`credentials/capture-test-account.txt`), never Pete's own accounts. Delete test captures and sign the test device out afterwards.
