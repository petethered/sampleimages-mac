# mac/CLAUDE.md

The SampleImages menu-bar app (Capture until 1.0.4; the bundle ID, Application Support folder, Keychain label and executable keep the old name on purpose): Swift 6, SwiftUI `MenuBarExtra`, macOS 14+, Apple silicon. Plan: `docs/plans/2026-12-14-capture-mac.md`. Spec: §6.2 of `docs/specs/2026-12-14-capture-design.md`.

## Layout

- `Package.swift`: SwiftPM only, with no `.xcodeproj`. Targets (design: `docs/specs/2026-12-21-structural-refactors-design.md`):
  - `CaptureCore` (library): all the logic, behind small protocols so tests can swap in fakes. **No UI framework:** `bin/check.sh` fails if it, or `CaptureCoreTests`, imports AppKit, Carbon, SwiftUI or Cocoa (`core_ui_imports` in `bin/lib.sh`).
  - `CapturePlatform` (library): the AppKit and Carbon adapters: `GlobalHotkey`, `PasteboardWatcher`, `ClipboardWriter`, `DropReader`, and the AppKit halves of `KeyCombo` (`display`, `NSEvent` initializers), `FrontApp` and the file-promise receiver.
  - `Capture` (executable): the SwiftUI app. `AppModel` is built from `AppDependencies`: `AppModel.live()` makes the real set at launch, tests make one from fakes. Its jobs are `AccountSession`, `RealtimeRunner` and `ShortcutController`; the Mac itself is behind `SystemServices`. Folders: `App/`, `Menu/`, `Settings/` (one file per pane), `Scrolling/`, `HUD/`, `Design/`.
  - Tests (Swift Testing): `CaptureCoreTests` (no AppKit), `CapturePlatformTests`, `CaptureTests` (the app model, through `@testable import Capture`), and `CaptureTestSupport`, a plain target with the shared fakes (one per file in `Fakes/`), fixtures and `EngineHarness`. It imports CaptureCore `@testable`, so `bin/build.sh` builds only the `Capture` product in release. App tests call `model.waitForIdle()`; give `EngineHarness` a real `sleep` for anything that runs `queue.run`, whose ticker spins with an instant one.
- `Resources/Info.plist`: bundle id `com.meezer.capturesampleimages`, `LSUIElement` (no Dock icon). `__VERSION__`/`__BUILD__` are filled in by `bin/build.sh`.
- `Resources/Capture.entitlements`: Apple Events only (browser page addresses).
- `Resources/art/`: the app icon (`AppIcon.svg`, direction A "Viewfinder link", picked 2026-12-14) and the dmg background (`dmg-background.svg`). `bin/make-art.sh` renders them (with `bin/render-svg.swift`, AppKit reads SVG) into `Resources/AppIcon.icns` and `Resources/dmg-background.tiff`, which are committed; rerun it after changing an SVG.
- `Resources/sparkle-public-key.txt`: the Sparkle update key's public half, put into Info.plist by `bin/build.sh`.
- `VERSION`: the marketing version (bump it for each release). The build number is the commit count on `main`.
- `bin/lib.sh`: shared colored output and the SUMMARY block.
- `bin/release-lib.sh`: the release helpers: feed writers and the parsing `release.sh` relies on. Tested by `bin/test-release.sh`, which `check.sh` runs.

`Sources/CaptureCore/` folders:
- `API/`: client, models, multipart.
- `Auth/`: Keychain token.
- `Image/`: normalising and Vision.
- `Store/`: records and the upload queue.
- `Inputs/`: where captures come from (clipboard, folder, Control-Shift-4, drops: `DropLoader`, `RemoteImageFetcher`; reading the drag pasteboard, `DropReader`, is in CapturePlatform) and their context.
- `Clipboard/`: writing, AI paste, link freshness.
- `Hotkey/`.
- `Settings/`.
- `Engine/`: `CaptureEngine`, the one entry point (ingest, delete, search, the records and the HUD), which forwards to `DropBatcher` (dropped images' batches), `LinkCopier` (the copy buttons and Control-Shift-4's link) and `RemoteSync` (captures made elsewhere) through `EngineContext`. HUD wording is in `HUDMessage.swift`.

## Commands (from `mac/`)

```sh
bin/check.sh                     # swift build + swift test → SUMMARY block
bin/check.sh --filter APIClient  # one suite
bin/build.sh                     # release build → build/SampleImages.app, signed
bin/build.sh --install           # + replace /Applications/SampleImages.app (removing an old Capture.app) and launch it
bin/release.sh --notes "…" [--no-upload]   # notarize, dmg, feed, upload, tag (Releasing)
```

## Rules

- **This folder is published** as the public repo sampleimages-mac at each release (root CLAUDE.md, "Public repos"). Every commit must pass `bin/public-scan.sh . --tree-only mac` from the repo root: no account addresses, hostnames, keys, home paths or private names. Private values go in `credentials/`.
- **Always build signed** with `Developer ID Application: MEEZER LLC (9D9QLD669R)`, including dev builds. macOS ties the Keychain token and the Screen Recording / Automation permissions to the code signature. An ad-hoc build would re-prompt and lose the token on every rebuild.
- No third-party dependencies, except Sparkle (SwiftPM resource bundles don't load from a hand-assembled `.app`; Sparkle is a framework that `build.sh` copies into `Contents/Frameworks`, so that doesn't apply to it).
- Swift 6 language mode. UI and pasteboard code is `@MainActor`; Vision and file I/O stay off the main actor.
- Never log the device token, OCR text, window titles or URLs. Use `os.Logger` (subsystem `com.meezer.capturesampleimages`) with `privacy: .private` for anything user-derived, and log errors as `LogText.describe(error)` (type, domain and code only: descriptions carry paths and server text). `bin/check.sh` fails on a log call that makes such text public.
- Never move, rename, modify or delete files in the user's screenshot folder.

## Design

Direction C, "Latest first", picked by Pete on 2026-12-14 from the canvas https://claude.ai/artifact/5QwXU5Uhob5Bh4B2FHgqMw.
- **Layout:** the newest capture is shown large, with Copy for AI paste as the one accent button. Earlier captures are compact rows with icon actions.
- **Tokens:** colour, spacing, radii and type live in `Sources/Capture/Design/DesignTokens.swift`. Use them, not literal values.
- **Accent:** `#D9542B` is the only accent. Status colours adapt to dark mode.
- **The menu-bar icon** opens the menu on a left or a right click (`StatusItemDropTarget` turns a right click on the button into a click).
- **Settings window:** direction S3, "Refined tabs" (picked 2026-12-14 on the same canvas): an icon-over-label tab bar, then right-aligned labels and native controls, with the account header (initial in the accent, status dot) as the signature. `Settings/SettingsView.swift` and one file per pane; the selected tab is remembered (`settingsTab`).
- **Screenshotting the menu:** `open -a /Applications/SampleImages.app --args -openMenuOnLaunch YES` opens the menu at launch; then `screencapture -l <window id>` (the menu window is owned by Capture, with no title).
- **Screenshotting the settings window:** computer use can't find the app (it isn't indexed), so launch it with `open -a /Applications/SampleImages.app --args -openSettingsOnLaunch YES` (optionally `defaults write com.meezer.capturesampleimages settingsTab capture` first) and capture with `screencapture -l <window id>`.

## Facts found the hard way

- **Screenshots are recognised by EXIF, not by process.**
  - macOS writes the EXIF user comment `Screenshot` into every screenshot, including ⌘⇧4 to the clipboard and `screencapture -c`.
  - The screenshot helper never appears as a running app or sends launch/quit notifications, which was checked live on 2026-12-14.
  - The pasteboard types don't help either: AppKit advertises PNG+TIFF for any PNG copy.
- **A `ScrollView` inside a `MenuBarExtra` window has no natural height.** Give it an explicit one, or the list collapses to nothing.
- **Finder puts a copied file's icon on the pasteboard as TIFF.** That's why a copy that includes a file URL is judged by the file.

## Live updates (Ably)

- `RealtimeClient` (CaptureCore/Realtime) listens on the account's Ably channel over SSE with `URLSession` bytes, no Ably SDK. `RealtimeRunner` runs it while signed in; it reconnects by itself and calls `engine.catchUp()` on every (re)connect.
- `CaptureEngine.apply` (`RemoteSync`) turns events into store changes: a capture made elsewhere is downloaded and stored with `source: .remote` (shown as "· other device"); deletes remove the record and its files from the app's store, never anything in the screenshot folder.
- **Own uploads echo back.** The server's `capture.created` for this Mac's own upload can arrive before the upload's response. `RemoteSync` waits 3 s (`CaptureEngine.echoSettle`), then skips it if the publicId is known or the pixels are already in the store, and a finished upload drops any `.remote` copy of the same capture.
- `URLSessionSSETransport` splits bytes on newlines itself: `AsyncLineSequence` drops the blank lines that end SSE messages.

## Drag and drop

- **The menu-bar icon:** `MenuBarExtra` has no drop API. `StatusItemDropTarget` finds this app's `NSStatusBarButton` (in its `NSStatusBarWindow`) and lays a transparent `DropCatcher` over it.
  - The catcher returns nil from `hitTest`, so clicks still open the menu; drags are routed by registered types.
  - It logs only "drag entered" and "drop" at notice level (category `drop`), never the content, so a drag test can be confirmed with `log show --predicate 'subsystem == "com.meezer.capturesampleimages" AND category == "drop"'`.
- **Dock-stack drags never drop on the icon or the open menu:** macOS reports them as leaving the icon at release (entered, then left, then ended, with no prepare). This was seen live 2026-12-14 and survived four fixes: matching the source's operations, keeping the accepted answer, opening the menu, and an AppKit catcher on the menu.
  - So a drag over the icon also shows `DropPanel`, a small "Drop here to upload" window just below it.
  - It's created at launch and only ordered in and out, so it's a known drop target before any drag starts.
  - It hides once the mouse button is released.
  - Finder drops land on the icon directly. The web app takes stack drags too.
- **The open menu** takes drops too (`MenuView.onDrop`), reading the drag pasteboard.
- **What a drop gives** (`DropReader`, for each pasteboard item, the first that applies):
  1. image files (read, never changed)
  2. image data, with the browser's address as its source
  3. a file promise (Chrome). It's taken up during the drop itself (`AppModel.ingestDrop` makes a `PendingPromise` per receiver), since AppKit expects that. DropLoader then waits up to 30 s for it, in drop order. The temp folder is deleted afterwards, and the file is judged by its bytes, not its name.
  4. an inline `data:` image
  5. an http(s) address, which `RemoteImageFetcher` downloads under the API's rules: public IPs only, default ports, at most 3 checked redirects, 10 s, 25 MB, image bytes, no cookies
  - **Keep the address checks in step:** `RemoteImageFetcher.isPublicIP` and the API's `RemoteImage::isPublicIp` share their list of ranges and test vectors.
- **Drag operations:** the catcher answers whichever of copy, generic or link the source allows (Dock stacks don't offer copy), and never move. Hovering checks pasteboard types only (`DropReader.mightAccept`).
- **What happens next:**
  - The engine (`ingestDropped`) stores each image as source `.dropped`, keeping a browser image's address as the `url` context.
  - Once all have uploaded within 60 s, it copies their links, one per line, with one clipboard write.
- **Logging:** `.info` lines aren't kept by the unified log. Use `.notice` for anything a live test needs to read back.

## Scrolling capture (⌃⇧S)

Spec `docs/specs/2026-12-15-scrolling-capture-design.md`, plan `docs/plans/2026-12-15-scrolling-capture.md`.
- **Flow** (`ScrollingCapture.swift`):
  1. A dimmed `SelectionOverlay` covers the display under the pointer, and the user drags out an area (under 40 pt cancels).
  2. `AreaDimmer` outlines the area and ignores the mouse, so scrolls and clicks reach the app underneath.
  3. A non-activating `KeyablePanel` beside the area shows the whole image so far (shrunk, `Stitcher.preview`), its height, gap and limit notes, and Done and Cancel.
- **Frames:** ScreenCaptureKit (`SCStream`, 60 fps max since 1.0.7, BGRA, sRGB) of just the area, with this app excluded from the filter. That's why the overlays and the panel never appear in frames. `FrameSink` stitches on its own queue.
- **Sessions:** every capture has a session number, checked after each `await` (stream start, finishing), after the gap alert and on stream errors. Leftover work from a cancelled capture can't touch a newer one or upload. Cancel or Esc during "Finishing…" drops the image.
- **Stitcher** (`CaptureCore/Image/Stitch/`: the frame state machine in `Stitcher.swift`, row and band comparison in `BandMatcher.swift`, placement and chrome in `ChromeMeasure.swift`, output in `Stitcher+Output.swift`, per-frame measures in `StitchFeatures.swift`; the shrunk preview in `Image/PreviewStrip.swift`). Rebuilt in 1.0.8 after Messages failed almost at once in 1.0.7:
  - **Placing a frame.** Each frame is matched to the reference (the last accepted frame). It's cut into up to 16 vertical bands; each band finds its own offset by correlating its per-row edge energy with the reference's (ZNCC, coarse then row by row, over pairs where a row changed; blank pairs count once something moved). The offset most bands agree on wins (votes within 2 rows count together; at least a fifth of the rows must overlap). Bands that disagree are outvoted: a bubble that stays put, columns drawn a frame late, shading. When the bands' offset doesn't check out (it and ±2 are tried), exact row hashes vote as before.
  - **Checking it.** The offset must line up row by row in the columns that agree (a `BandMask`): 80% of the rows with something in them. Rows match if their colours are near (1.0.7's fuzzy rule) or, failing that, their shapes (grey steps between pixels): Messages shades bubbles by screen position, so colours never match as they scroll. A band with detail that stays put while the rest moves is left out without counting against the offset (a fixed sidebar can't veto a scroll).
  - **No movement.** If the bands agree on 0, it's a change in place and becomes the reference (before the first move, it's also what the image shows). If nothing places a frame and under 25% of the band rows with something in them changed, it's in place too.
  - **Holding frames.** Apps redraw a scrolling view in pieces (seen in every Messages capture): part of a frame still shows the reference, or some columns lag a frame. Such a frame (columns left out of the match, or over 20% of its detailed content rows unchanged although it moved) is held back (`.held`), not made the reference; the next frame usually replaces it. A held frame is used anyway: when the next frame can't be placed without it, when it reached further than the next (the scrolling turned back: only rows it proves are content are added), or when frames stop. A frame that can't be placed is held too: it's a gap only after 3 such frames in a row, or when frames stop. `FrameSink` calls `settle()` after 0.25 s without a frame and when Done is pressed (so a last-moment gap still gets the alert).
  - The image grows at both ends (since 1.0.6). Output is `header + body + footer`, where the body is content only. `shift` places the reference over the body.
  - Each move measures the chrome (the rows at each end not shown to move with the content) and errs tall: a row is content only on evidence (it has detail, it changed, and it matches at the offset). The header is the highest frame's rows above the body and the footer the lowest frame's rows below it (`headerEdge`/`footerEdge`), so the ends always meet the body. When a later frame proves some of those rows are content, they move from the footer or header into the body (before 1.0.8 they were then in both). New rows may come from what was taken for chrome only if they're blank.
  - The preview is kept shrunk as rows are added (`PreviewStrip`), so it costs little however tall the image is.
  - It caps at `min(20,000, 50,000,000 ÷ width)` px; the end that grew loses what doesn't fit, and nothing is placed after (held frames included).
  - Speed, release build, Messages 2545×1209: median 3 ms a frame, 90% under 14 ms (the per-row measures and unchanged-row checks run on all cores, `inChunks`). ScreenCaptureKit drops frames while the queue is busy, which holding copes with.
  - **Never index outside a frame.** 1.0.8 crashed on fast flicks: a frame placed clear of the image (chrome erring tall on a mostly blank page) asked for rows beyond its own edges, and a kept far end could leave the body past the footer's edge. A frame must reach the image (else it's held, then a gap), and the footer always starts where the body ends. `randomFlicksNeverCrash` fuzzes this; run it with more seeds in release after touching the growth code.
  - **What doesn't work:** a blank stretch taller than about the area, crossed in one flick. Nothing overlaps, so no image matcher can tell how far it went: that's a gap (one of Pete's 11 test captures).
  - **Diagnostics switch:** `defaults write com.meezer.capturesampleimages scrollingDiagnostics -bool YES` saves every frame of each capture (up to 900) as PNGs in a new folder under `~/Library/Caches/com.meezer.capturesampleimages/scrolling-diagnostics/`. Replay them with the command below. Turn it off with `defaults delete com.meezer.capturesampleimages scrollingDiagnostics`, and delete the folders afterwards: they're screenshots of whatever was captured.
  - To tune it on real pixels, put PNG frames in a folder and run `STITCH_FRAMES_DIR=<dir> [STITCH_EXPECT_HEIGHT=<px>] [STITCH_ALLOW_LOST=1] [STITCH_TRACE=1] swift test -c release -Xswiftc -enable-testing --filter StitcherRealFrames`. It fails if any frame is lost (unless allowed), prints the time per frame, writes `stitched.png` there, and with `STITCH_TRACE` prints each frame's outcome and the reference's page position. A good cross-check: chain each consecutive pair's band offset (most bands agree) into the page's travel; the image should be the frame height plus that span, and every accepted move should equal the chain's.
- **Esc** is a global shortcut only while a capture is active (`KeyCombo.escape`), so it cancels whichever app has the keyboard. Return is never grabbed globally. Sleep, a locked screen, the display going away or the stream stopping all cancel.
- **Shortcuts:** every `GlobalHotkey` has its own id, and the Carbon handler only acts on its own. Before 1.0.5 one handler answered every press.
- **Output:** the result is a PNG into `engine.ingest(source: .hotkey, copyLink: .whenUploaded(clipboardChangeCount:))`. Its link is copied whenever the upload finishes, unless the clipboard changed after Done (the count is taken at Done, before OCR, which can take seconds on a tall image). Context is the window under the area (`ContextProvider.windowUnder`). Tall images are read by OCR in bands (`VisionAnalyzer.tiles`).
- **Permission:** Screen Recording only. ScreenCaptureKit makes macOS 15+ ask about once a month whether to keep allowing it; Pete accepted that.

## Permissions

- **Screen Recording:** needed for Control-Shift-4, scrolling capture, and for window titles in the context. Without it, titles are blank. macOS asks the first time `screencapture -i` runs.
- **Automation:** asked once per browser, for the page address. If it's denied, the address is skipped.
- **The clipboard watcher needs neither.**

## Releasing

One command, from a clean, pushed `main`: bump `VERSION`, commit, push, then `bin/release.sh --notes "What changed"`. It:
1. checks the branch, the tree, the notary profile, the Sparkle key, that the dmg name is new (dmgs are cached for a year, so a name is never reused), and that the build number is above the live one (Sparkle ignores anything else). If the live `latest.json` can't be read, it stops rather than assume a first release;
2. builds; notarizes and staples the app; makes the dmg with `bin/make-dmg.sh` (a 660×400 window: background, app on the left, Applications on the right, the app icon as the volume icon; Finder lays it out by AppleScript, so no volume named SampleImages may be mounted); signs, notarizes and staples the dmg;
3. checks Gatekeeper on the app, the dmg and a quarantined copy (all must say `source=Notarized Developer ID`);
4. signs the dmg for Sparkle and writes `appcast.xml` (newest release only) and `latest.json` (the web download page);
5. uploads the dmg (`SampleImages-<v>.dmg`) to `sampleimages.com/download/` (the same folder capture.sampleimages.com/download/ serves, so 1.0.3 and older still find the feed), checks it answers with the signed length, and only then uploads the two feed files;
6. probes the live files and tags `mac-v<version>`.

Output lands in `mac/release/` (gitignored). Notarization takes about a minute per round.

- **Release settings** (the server, its ssh key, and the notarytool keychain profile) are in `credentials/release.env`, gitignored; the environment overrides them. `bin/release.sh` stops if any is missing. If Apple rejects a build, the script prints the issues and saves the log as `release/notary-<app|dmg>.log`; nothing is uploaded.
- **The Sparkle key** is in the login Keychain under account `com.meezer.capturesampleimages`, with a backup in `credentials/sparkle-private-key.txt`. On a new Mac: `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account com.meezer.capturesampleimages -f ../credentials/sparkle-private-key.txt`. Losing it means installed copies can't be updated: they'd need a manual reinstall.
- **In the app:** Sparkle checks daily. A scheduled check that finds an update shows a notice in the menu ("SampleImages x is available." → Install…) rather than a window; Settings → General has the toggle and "Check now…". There's no menu-footer link: a fifth link doesn't fit the menu's width. The XPC services are removed from the embedded framework (not sandboxed).
- **The server:** `web/public/.htaccess` keeps `/download` on the web app while serving files under `/download/` directly (feed files no-cache, dmgs cached for good). `web/bin/deploy.sh` never touches `download/`.

## Where data lives

- Settings: `UserDefaults` (domain `com.meezer.capturesampleimages`). The `apiBase` key overrides the API host for development: `defaults write com.meezer.capturesampleimages apiBase https://…` (plain http only to localhost; anything else is ignored).
- Captures, thumbnails and the upload queue: `~/Library/Application Support/Capture/` (`records.json`, `images/`, `thumbs/`; the newest 50), readable by the user only (0700 folders, 0600 files). An unreadable `records.json` is moved aside to `records.json.bad`, never overwritten.
- Control-Shift-4 captures land in `~/Library/Caches/com.meezer.capturesampleimages/hotkey/` and are deleted once stored.
- Device token: login Keychain, service `com.meezer.capturesampleimages`, account `deviceToken`.

## Testing against the live API

Use only the test account in `credentials/capture-test-account.txt`, never a personal account. Delete test captures and sign the test device out afterwards.
