# mac/CLAUDE.md

The SampleImages menu-bar app (Capture until 1.0.4; the bundle ID, Application Support folder, Keychain label and executable keep the old name on purpose): Swift 6, SwiftUI `MenuBarExtra`, macOS 14+, Apple silicon. Plan: `docs/plans/2026-12-14-capture-mac.md`. Spec: §6.2 of `docs/specs/2026-12-14-capture-design.md`.

## Layout

- `Package.swift`: SwiftPM only, with no `.xcodeproj`. Three targets:
  - `CaptureCore` (library): all the logic, behind small protocols so tests can swap in fakes.
  - `Capture` (executable): the thin SwiftUI shell.
  - `CaptureCoreTests` (Swift Testing).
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
- `Inputs/`: where captures come from (clipboard, folder, Control-Shift-4, drops: `DropReader`, `DropLoader`, `RemoteImageFetcher`) and their context.
- `Clipboard/`: writing, AI paste, link freshness.
- `Hotkey/`.
- `Settings/`.
- `CaptureEngine.swift`: ties these together.

## Commands (from `mac/`)

```sh
bin/check.sh                     # swift build + swift test → SUMMARY block
bin/check.sh --filter APIClient  # one suite
bin/build.sh                     # release build → build/SampleImages.app, signed
bin/build.sh --install           # + replace /Applications/SampleImages.app (removing an old Capture.app) and launch it
bin/release.sh --notes "…" [--no-upload]   # notarize, dmg, feed, upload, tag (Releasing)
```

## Rules

- **Always build signed** with `Developer ID Application: MEEZER LLC (9D9QLD669R)`, including dev builds. macOS ties the Keychain token and the Screen Recording / Automation permissions to the code signature. An ad-hoc build would re-prompt and lose the token on every rebuild.
- No third-party dependencies, except Sparkle (SwiftPM resource bundles don't load from a hand-assembled `.app`; Sparkle is a framework that `build.sh` copies into `Contents/Frameworks`, so that doesn't apply to it).
- Swift 6 language mode. UI and pasteboard code is `@MainActor`; Vision and file I/O stay off the main actor.
- Never log the device token, OCR text, window titles or URLs. Use `os.Logger` (subsystem `com.meezer.capturesampleimages`) with `privacy: .private` for anything user-derived.
- Never move, rename, modify or delete files in the user's screenshot folder.

## Design

Direction C, "Latest first", picked by Pete on 2026-12-14 from the canvas https://claude.ai/artifact/5QwXU5Uhob5Bh4B2FHgqMw.
- **Layout:** the newest capture is shown large, with Copy for AI paste as the one accent button. Earlier captures are compact rows with icon actions.
- **Tokens:** colour, spacing, radii and type live in `Sources/Capture/DesignTokens.swift`. Use them, not literal values.
- **Accent:** `#D9542B` is the only accent. Status colours adapt to dark mode.
- **The menu-bar icon** opens the menu on a left or a right click (`StatusItemDropTarget` turns a right click on the button into a click).
- **Settings window:** direction S3, "Refined tabs" (picked 2026-12-14 on the same canvas): an icon-over-label tab bar, then right-aligned labels and native controls, with the account header (initial in the accent, status dot) as the signature. `SettingsView.swift`; the selected tab is remembered (`settingsTab`).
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

- `RealtimeClient` (CaptureCore/Realtime) listens on the account's Ably channel over SSE with `URLSession` bytes, no Ably SDK. `AppModel.startRealtime()` runs it while signed in; it reconnects by itself and calls `engine.catchUp()` on every (re)connect.
- `CaptureEngine.apply` turns events into store changes: a capture made elsewhere is downloaded and stored with `source: .remote` (shown as "· other device"); deletes remove the record and its files from the app's store, never anything in the screenshot folder.
- **Own uploads echo back.** The server's `capture.created` for this Mac's own upload can arrive before the upload's response. The engine waits 3 s, then skips it if the publicId is known or the pixels are already in the store, and a finished upload drops any `.remote` copy of the same capture.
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
- **Stitcher** (`CaptureCore/Image/Stitcher.swift`):
  - It matches each frame to the last accepted one by row hashes: moved rows vote for the offset, and one-colour or common rows don't vote. The winning offset must then agree across the whole overlap (80% of the rows with something in them), so a repeated element (a date separator, a button) can't place a frame.
  - The image grows at both ends: scrolling down adds below, scrolling up adds above (since 1.0.6). Output is `header + body + footer`, where the body is content only. `shift` places the last frame over the body.
  - Each move measures the chrome (the rows at each end not shown to move with the content) and errs tall. A row is content only on evidence: it has detail, it changed, and it matches at the offset. So solid padding, rows that changed in place, and blank page at the ends count as chrome.
  - Erring tall is safe because the header is the highest frame's rows above the body start and the footer the lowest frame's rows below the body end (`headerEdge`/`footerEdge`). The ends always meet the body, and the image spans the highest and lowest points reached. Erring short would copy chrome into the body: that was the review's critical finding on the first 1.0.6 draft.
  - The placement check uses a strict chrome instead (only the rows shown to be out of step), so a repeated element can't pass on a few rows. Voting counts only rows inside the last move's chrome: rows landing in a tall composer drowned long moves' votes in 1.0.5.
  - The preview is kept shrunk as rows are added (`PreviewStrip`, box-averaged by a whole factor), so it costs little however tall the image is.
  - Moving over what's already captured, and in-place changes (at most 25% of the rows with something in them), add nothing. A frame that can't be placed is a gap, cleared by scrolling back. Blank rows don't count, so a flick on a mostly blank page is a gap, not "unchanged".
  - It caps at `min(20,000, 50,000,000 ÷ width)` px.
  - **Matching is fuzzy (1.0.7).** Two rows are the same if identical, or if their colour bytes differ by at most 3 on average and at most 1 in 20 of their ink bytes differs by more than 32. So rendering noise passes, a flat colour change doesn't (white page against a light grey composer), and two different sparse rows don't. When no offset comes from identical rows, the 3 offsets where row brightness lines up best are tried under the same strict check. Rows that didn't change in place (a solid composer) never vote and never count for or against an offset.
  - Speed, release build, 1600×1800 area: about 8 ms a frame, 20 ms when nothing matches exactly. ScreenCaptureKit drops frames while the queue is busy.
  - **Diagnostics switch:** `defaults write com.meezer.capturesampleimages scrollingDiagnostics -bool YES` saves every frame of each capture (up to 900) as PNGs in a new folder under `~/Library/Caches/com.meezer.capturesampleimages/scrolling-diagnostics/`. Replay them with the command below. Turn it off with `defaults delete com.meezer.capturesampleimages scrollingDiagnostics`, and delete the folders afterwards: they're screenshots of whatever was captured.
  - To tune it on real pixels, put PNG frames in a folder and run `STITCH_FRAMES_DIR=<dir> [STITCH_EXPECT_HEIGHT=<px>] swift test --filter StitcherRealFrames`. It writes `stitched.png` there.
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

- **Notarization** uses the keychain profile `<notary-profile>` (MEEZER team; profiles aren't per app). Override with `NOTARY_PROFILE=…`. If Apple rejects a build, the script prints the issues and saves the log as `release/notary-<app|dmg>.log`; nothing is uploaded.
- **The Sparkle key** is in the login Keychain under account `com.meezer.capturesampleimages`, with a backup in `credentials/sparkle-private-key.txt`. On a new Mac: `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account com.meezer.capturesampleimages -f ../credentials/sparkle-private-key.txt`. Losing it means installed copies can't be updated: they'd need a manual reinstall.
- **In the app:** Sparkle checks daily. A scheduled check that finds an update shows a notice in the menu ("SampleImages x is available." → Install…) rather than a window; Settings → General has the toggle and "Check now…". There's no menu-footer link: a fifth link doesn't fit the menu's width. The XPC services are removed from the embedded framework (not sandboxed).
- **The server:** `web/public/.htaccess` keeps `/download` on the web app while serving files under `/download/` directly (feed files no-cache, dmgs cached for good). `web/bin/deploy.sh` never touches `download/`.

## Where data lives

- Settings: `UserDefaults` (domain `com.meezer.capturesampleimages`). The `apiBase` key overrides the API host for development: `defaults write com.meezer.capturesampleimages apiBase http://…`.
- Captures, thumbnails and the upload queue: `~/Library/Application Support/Capture/` (`records.json`, `images/`, `thumbs/`; the newest 50).
- Control-Shift-4 captures land in `~/Library/Caches/com.meezer.capturesampleimages/hotkey/` and are deleted once stored.
- Device token: login Keychain, service `com.meezer.capturesampleimages`, account `deviceToken`.

## Testing against the live API

Use **test@example.com** (`credentials/capture-test-account.txt`), never Pete's own accounts. Delete test captures and sign the test device out afterwards.
