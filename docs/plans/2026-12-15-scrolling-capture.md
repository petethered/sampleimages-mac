# Scrolling capture (Mac) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** ⌃⇧S (or the menu) lets you drag an area, scroll it yourself, and upload one tall stitched screenshot through the ⌃⇧4 path.

**Architecture:** A pure `Stitcher` in CaptureCore matches each frame to the last accepted one by row hashes and appends the new rows above any sticky footer. The app target adds a `ScrollingCapture` controller: selection overlay → ScreenCaptureKit stream of the area (own app excluded) → stitcher on a serial queue → a non-activating panel with the preview, Done and Cancel. Finishing encodes PNG and calls `engine.ingest(source: .hotkey, …, copyLink: .whenUploaded)`.

**Tech Stack:** Swift 6, SwiftUI/AppKit, ScreenCaptureKit, Vision, Swift Testing; React/CSS for the web fix.

**Spec:** `docs/specs/2026-12-15-scrolling-capture-design.md`

## Global Constraints

- macOS 14+, Swift 6 language mode, no new dependencies; always build signed (`mac/bin/build.sh`).
- Permissions: Screen Recording only. No Accessibility, no Input Monitoring, no new Info.plist usage strings.
- Cap: output height ≤ `min(20_000, 50_000_000 / widthPx)` px; at the cap the panel says exactly "Reached the longest capture SampleImages can upload".
- Upload: PNG; `ImageNormalizer` already turns a PNG over 25 MB (`maxUploadBytes` 26_214_400) into JPEG.
- ⌃⇧4 (`InteractiveCapture`, `screencapture -i`) and ⌘⇧4 (`FolderWatcher`) behave exactly as before.
- The app's own windows never appear in a captured frame (exclude the app in `SCContentFilter`).
- Esc always cancels while a scrolling capture is active (temporary global hotkey); Return is never grabbed globally.
- Never log OCR text, window titles or URLs. Never rename the bundle ID, Keychain item or settings keys.
- Settings labels: "Capture shortcut" (unchanged), new "Scrolling capture shortcut". Menu item: "Scrolling capture".

## Review Focus

1. **Content that changes in place while you hold still** (blinking caret, hover highlight, spinner): expect nothing appended and no gap. Test: `inPlaceChangeIsIgnored` (Task 1).
2. **Blank stretches** (whitespace between paragraphs, empty editor lines) inside the scrolled content: expect exact output, no duplicated or missing band. Test: `blankStretchesStitchExactly` (Task 1).
3. **Two shortcuts plus Esc registered at once**: each press runs only its own action (today every handler matches on the signature alone). Test: `hotkeysHaveDistinctIDs` (Task 4).
4. **Copying something else while a long upload runs**: the finished link must not overwrite it. Test: `scrollingLinkNotCopiedAfterClipboardChanged` (Task 3).
5. **A 20,000 px image on the web capture page**: readable at full width with its own scroll, not a sliver. Test in `CapturePage.test.tsx` (Task 6).

---

### Task 1: Stitcher (CaptureCore)

**Files:**
- Create: `mac/Sources/CaptureCore/Image/Stitcher.swift`
- Test: `mac/Tests/CaptureCoreTests/StitcherTests.swift`

**Interfaces:**
- Produces:
  - `public struct StitchFrame: Sendable { public let width: Int; public let height: Int; public let pixels: [UInt8] }`: 4 bytes per pixel, tightly packed rows; `init(width:height:pixels:)`.
  - `public final class Stitcher` with `init(width: Int, height: Int, maxHeight: Int? = nil)` (nil means `Stitcher.maxHeight(forWidth:)`), `static func maxHeight(forWidth: Int) -> Int`, `@discardableResult func add(_ frame: StitchFrame) -> StitchOutcome`, `var height: Int`, `var hasGap: Bool`, `var reachedLimit: Bool`, `var pixels: [UInt8]` (the output rows), `func image(bitmapInfo: CGBitmapInfo = BGRA) -> CGImage?`, `func tail(rows: Int) -> CGImage?` (the preview).
  - `public enum StitchOutcome: Equatable { case started, appended(Int), unchanged, scrolledBack, lost, reachedLimit }`

**The algorithm** (not determined by the tests):
- Hash each row (64-bit FNV-1a over the row's bytes). A row is *uniform* if all its pixels are equal.
- `static` rows: `F[i] == L[i]` (L = the last accepted frame). All rows static → `.unchanged`.
- Votes: index L's row hashes → positions. For each non-static, non-uniform row i of F whose hash occurs ≤ 3 times in L, vote `d = p - i` for each position p. Take the d with the most votes. Accept it if `votes ≥ 4` and `votes / candidates(d) ≥ 0.5`, where candidates(d) counts the eligible rows with `0 ≤ i + d < H`.
- No accepted d: if non-static rows ≤ 25% of H → `.unchanged` (an in-place change); else `.lost`, `hasGap = true`, L is kept.
- `d < 0` → `.scrolledBack` (clears `hasGap`, keeps L). `d > 0` → clears `hasGap`, then:
  - footer `f` = the trailing run of static rows of F.
  - Output invariant: `output = body + footer`, where body holds content up to L's row `H - fPrev` and footer is L's rows `[H - fPrev, H)`.
  - Drop the old footer. Then:
    - if `H - f + d ≥ H - fPrev`: append F rows `[H - fPrev - d, H - f)`;
    - otherwise pop the surplus rows from the body.
  - Append F's rows `[H - f, H)` as the new footer, and set `L = F`, `fPrev = f`.
  - `H - fPrev - d < 0` → `.lost`.
- Truncate the body so the output never exceeds maxHeight. At the cap → `reachedLimit = true` and `.reachedLimit`; later frames return `.reachedLimit`.

- [ ] **Step 1: Write the failing tests** in `StitcherTests.swift`, with a helper that builds a "page" of N distinct rows (a seeded random pattern per row) and cuts frames as windows `page[o ..< o + H]`, optionally with fixed header/footer rows overlaid:
  - `steadyScrollIsExact`: offsets 0, 37, 74 … to 1000 (H 120, W 64) → `pixels == page[0 ..< 1000 + 120]`, no gap.
  - `stickyHeaderAndFooterAppearOnce`: 20-row header plus 16-row footer over a scrolling body → `header + body[0 ..< last + bodyH] + footer`.
  - `scrollingBackAddsNothing`: offsets 0, 40, 80, 40, 0, 40, 80, 120 → `page[0 ..< 120 + H]`; the 4th and 5th outcomes are `.scrolledBack`.
  - `jumpBiggerThanAreaIsAGap`: offsets 0, H + 50 → `.lost`, `hasGap`, height == H; then offset 60 → appended, `!hasGap`; then 100 → exact `page[0 ..< 100 + H]`.
  - `identicalFramesAddNothing`: the same frame 3× → `.started`, `.unchanged`, `.unchanged`; height == H.
  - `inPlaceChangeIsIgnored`: frame 0, then frame 0 with 3 rows altered → `.unchanged`, no gap, output == the first frame.
  - `blankStretchesStitchExactly`: a page with 3 stretches of 50 uniform white rows, offsets steps of 30 → exact.
  - `narrowAreaCapsAt20000`: W 100, page 25_000 rows, steps of 110 (H 200) → height == 20_000, `reachedLimit`, the last outcome `.reachedLimit`; `Stitcher.maxHeight(forWidth: 100) == 20_000`.
  - `wideAreaCapsAt50Megapixels`: `maxHeight(forWidth: 4000) == 12_500`; a stitcher with W 4000, H 200 and offsets to past 12_500 → height == 12_500.
- [ ] **Step 2:** `cd mac && bin/check.sh --filter Stitcher`. Expected: build FAIL (no `Stitcher`).
- [ ] **Step 3:** Implement `Stitcher.swift` as above.
- [ ] **Step 4:** `bin/check.sh --filter Stitcher`. Expected: PASS, all 9.
- [ ] **Step 5:** Commit "Mac: stitcher for scrolling capture".

### Task 2: OCR on tall images

**Files:**
- Modify: `mac/Sources/CaptureCore/Image/ImageAnalyzer.swift`
- Test: `mac/Tests/CaptureCoreTests/ImageAnalyzerTests.swift`

**Interfaces:**
- Produces: `static func tiles(height: Int, width: Int) -> [OCRTile]` on `VisionAnalyzer`, with `struct OCRTile: Equatable { let crop: Range<Int>; let owned: Range<Int> }`.
  - An image is tiled only when `height > 2 * max(width, 1000)`.
  - Tile height is `max(width, 1000)`; each crop extends 64 rows past its owned range at the bottom.
  - The owned ranges partition `0 ..< height` top to bottom.
- `run` OCRs each crop and keeps observations whose centre falls in the tile's owned rows, so lines come out top to bottom with none repeated. Classification runs once, on the top tile.

- [ ] **Step 1: Failing tests:**
  - `shortImageIsOneTile`: `tiles(height: 1800, width: 1200) == [OCRTile(crop: 0..<1800, owned: 0..<1800)]`;
  - `tallImageTilesPartitionRows`: `tiles(height: 20_000, width: 1600)`, with owned ranges contiguous from 0 to 20_000, each crop ⊇ its owned range, and the crop upper bound `min(owned.upper + 64, 20_000)`;
  - `tallImageReadsTopToBottom`: a 1000×5200 image rendered with the text "FIRST" near the top and "LAST" near the bottom (CoreText into a CGContext, as `Fixtures` does) → `ocr` contains FIRST before LAST.
- [ ] **Step 2:** `bin/check.sh --filter ImageAnalyzer`. Expected: FAIL (no `tiles`).
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `bin/check.sh --filter ImageAnalyzer`. Expected: PASS.
- [ ] **Step 5:** Commit "Mac: OCR tall images in tiles, top to bottom".

### Task 3: Engine: copy the link whenever the upload finishes; context from the window under the area

**Files:**
- Modify: `mac/Sources/CaptureCore/CaptureEngine.swift`, `Store/CaptureRecord.swift`, `Clipboard/ClipboardWriter.swift`, `Inputs/CaptureContext.swift`
- Test: `CaptureEngineTests.swift`, `CaptureContextTests.swift`

**Interfaces:**
- Produces:
  - `public enum LinkCopy: Sendable { case withinWindow, whenUploaded }`;
  - `ingest(_:source:frontmost:filename:sourceURL:copyLink: LinkCopy = .withinWindow)`;
  - `CaptureRecord.copyUnlessClipboardChangedFrom: Int?` (optional, so old stores decode);
  - `ClipboardWriter.changeCount: Int`.
- `.whenUploaded` (hotkey source only):
  - sets `copyURLWhenUploadedBy = .distantFuture` and `copyUnlessClipboardChangedFrom = writer.changeCount`;
  - on upload, copies only if `writer.changeCount` still equals it, otherwise announces `linkReady`;
  - at the 60 s check, while still uploading, it announces `dropUploading` ("Uploading… the link will be copied when it's done") instead of `stillUploadingLink`.
- `FrontApp.windowTitle: String?` (default nil). `ContextProvider` uses it before `windowTitle(pid)`.
- `ContextProvider.windowUnder(_ point: CGPoint, in windows: [[String: Any]], excludingPID: pid_t) -> (pid: pid_t, title: String?)?` returns the first layer-0 window (in front-to-back order) whose `kCGWindowBounds` contains the point.

- [ ] **Step 1: Failing tests:**
  - `scrollingLinkCopiedAfterLongUpload`: ingest `.hotkey` with `.whenUploaded`, advance 300 s, upload → the clipboard holds the URL and the HUD says "✓ Link copied";
  - `scrollingLinkNotCopiedAfterClipboardChanged`: same, but write "other" to the harness pasteboard before upload → the clipboard is still "other" and the HUD says "Link ready in SampleImages";
  - `scrollingStillUploadingSaysItWillCopy`: `hotkeyDeadlinePassed` on a queued `.whenUploaded` record → "Uploading… the link will be copied when it's done";
  - `explicitWindowTitleWins` (CaptureContextTests): `FrontApp(windowTitle: "Doc")` → `context.window == "Doc"`;
  - `windowUnderPointSkipsOwnAndOtherLayers`: three synthetic window dicts (own pid at layer 0, another app at layer 25, the target at layer 0) → the target's pid and title.
- [ ] **Step 2:** `bin/check.sh --filter "CaptureEngine|CaptureContext"`. Expected: FAIL (build).
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same command. Expected: PASS, with the existing hotkey tests unchanged.
- [ ] **Step 5:** Commit "Mac: scrolling captures copy their link whenever the upload finishes".

### Task 4: Second shortcut, Settings row, menu item

**Files:**
- Modify:
  - `CaptureCore/Hotkey/GlobalHotkey.swift` (a per-instance id; the handler matches the id, not only the signature);
  - `Hotkey/KeyCombo.swift` (`static let controlShiftS`, `static let escape` with keyCode `kVK_Escape` and modifiers 0);
  - `Settings/AppSettings.swift` (`scrollHotkey: KeyCombo?`, key `scrollHotkey`, default ⌃⇧S, empty Data = off);
  - `Capture/AppModel.swift`, `Capture/SettingsView.swift`, `Capture/MenuView.swift`.
- Test: `KeyComboTests.swift`

**Interfaces:**
- Produces:
  - `enum ShortcutAction { case capture, scrollingCapture }` (app target);
  - `AppModel.setHotkey(_:for:)`, `pauseHotkey(_:)`, `resumeHotkey(_:)`, `shortcutMessage(for:) -> String?`, `startScrollingCapture()`.
  - Choosing the other action's combo gives the message "\(combo.display) is already the \(other label)."
  - `shortcutUnavailable` covers both shortcuts at launch.
- Settings: a "Scrolling capture shortcut" row under "Capture shortcut", using the same recorder. Its hint is "Drag an area, then scroll. Done or ↩ finishes, Esc cancels." Check that the pane still fits `settingsPaneHeight`.
- Menu: a "Scrolling capture" footer link before "Settings…". It closes the menu window first, then starts.

- [ ] **Step 1: Failing tests:**
  - `controlShiftSDisplay`: `KeyCombo.controlShiftS.display == "⌃⇧S"`;
  - `scrollHotkeyDefaultsPersistsAndTurnsOff`: a fresh defaults suite gives `.controlShiftS`, set nil → a new `AppSettings` reads nil, set ⌘⇧9 → reads back;
  - `hotkeysHaveDistinctIDs` (`@MainActor`): two `GlobalHotkey` instances have different `hotkeyID`.
- [ ] **Step 2:** `bin/check.sh --filter KeyCombo`. Expected: FAIL (build).
- [ ] **Step 3:** Implement. `startScrollingCapture` is a stub calling the Task 5 controller; it lands in Task 5.
- [ ] **Step 4:** `bin/check.sh`. Expected: PASS, the whole suite.
- [ ] **Step 5:** Commit "Mac: a second shortcut for scrolling capture".

### Task 5: The scrolling capture itself (app target)

**Files:**
- Create: `mac/Sources/Capture/ScrollingCapture.swift` (the controller and the stream), `mac/Sources/Capture/ScrollingOverlay.swift` (the selection and dimming windows), `mac/Sources/Capture/ScrollingPanel.swift` (the SwiftUI panel)
- Modify: `AppModel.swift`, `DesignTokens.swift` (panel sizes)

**Interfaces:**
- Consumes: `Stitcher` and `StitchFrame` (Task 1), `ingest(copyLink: .whenUploaded)` and `FrontApp.windowTitle` plus `windowUnder` (Task 3), `KeyCombo.escape` and `GlobalHotkey` (Task 4).
- Produces: `@MainActor final class ScrollingCapture { init(onFinish: @escaping (Data, FrontApp?) -> Void, onDenied: @escaping () -> Void); func start(); var isActive: Bool }`.

**Decided behaviour:**
- **Start:** if `CGPreflightScreenCaptureAccess()` is false, call `onDenied` (the ⌃⇧4 message plus opening Settings). Starting while a capture is active does nothing.
- **Select:** a borderless panel over the `NSScreen` under the pointer at `.screenSaver` level, dimmed black 0.3, with a crosshair cursor (the app activates for the drag).
  - Drag a rect, snapped to whole pixels; a rect under 40×40 pt cancels.
  - After the drag, re-activate the previously frontmost app so keyboard scrolling reaches it.
- **Scroll phase:**
  - An overlay window with `ignoresMouseEvents = true`: it dims outside the area and draws a 2 pt accent border just outside it, so all scrolls and clicks pass through.
  - The panel sits beside the area: to the right if it fits, else the left, else inside the bottom right.
- **Stream:**
  - `SCContentFilter(display:excludingApplications: [own app], exceptingWindows: [])`;
  - `sourceRect` = the area in display points, top-left origin;
  - width and height = the area × `backingScaleFactor`;
  - BGRA, `showsCursor = false`, `minimumFrameInterval` 1/20 s, `queueDepth` 4;
  - only `SCFrameStatus.complete` frames are used;
  - each frame is copied row by row (honouring `bytesPerRow`) into a `StitchFrame` and fed to the stitcher on one serial queue;
  - the UI state (height, gap, limit, the preview tail of 600 rows) is published to the main actor at most 8 times a second.
- **Esc:** `GlobalHotkey` with `KeyCombo.escape`, registered on start and unregistered on every exit path.
- **Ending it without the user:** stream errors, `NSWorkspace.screensDidSleepNotification`, `willSleepNotification` and `NSApplication.didChangeScreenParametersNotification` (when the area's display is gone) all cancel.
- **Done:**
  - with `hasGap`, an `NSAlert` reads "The capture has a gap" with "Keep the part above the gap" and "Keep scrolling";
  - then stop the stream, `stitcher.image()` → PNG (`ImageNormalizer.encode`) off the main actor, and `onFinish(png, front)`;
  - `front` = `windowUnder` the area's centre (excluding own pid), mapped to `FrontApp` through `NSRunningApplication`, with `windowTitle` set.
- **Panel copy:**
  - the title is "Scrolling capture";
  - the height line reads "1,240 px tall";
  - the gap note: "Scrolled too far: scroll back up to the end of the preview";
  - the limit note is the Global Constraints text;
  - the buttons are "Cancel" and "Done" (accent, `.defaultAction`);
  - before any movement: "Scroll the area to capture more".
- **AppModel:** `startScrollingCapture()` creates or uses the controller. `onFinish` calls `engine.ingest(png, source: .hotkey, frontmost: front, filename: nil, copyLink: .whenUploaded)`. The shortcut and the menu item both call it.

- [ ] **Step 1:** `cd mac && bin/check.sh`. Expected: PASS (it builds the app target and runs the suite).
- [ ] **Step 2:** `bin/build.sh` (signed; not `--install`). Expected: `build/SampleImages.app` with "Signed" in the SUMMARY.
- [ ] **Step 3:** Commit "Mac: scrolling capture (⌃⇧S)".

### Task 6: Tall images on the web capture page

**Files:**
- Modify: `web/src/capture/CapturePage.tsx`, `web/src/styles/app.css`
- Test: `web/src/capture/CapturePage.test.tsx`

- [ ] **Step 1: Failing test** `tall captures scroll at full width`: a capture with width 1600 and height 20000 → `.detail-image` has the class `detail-image-tall`; a 1600×1000 capture doesn't.
- [ ] **Step 2:** `cd web && npx vitest run src/capture/CapturePage.test.tsx`. Expected: FAIL.
- [ ] **Step 3:** Add the class when `height > 2.5 * width`. In CSS, `.detail-image-tall` gets `max-height: 62vh; overflow-y: auto`, and its `img` gets `width: 100%; max-height: none`.
- [ ] **Step 4:** `bin/check.sh`. Expected: PASS. Then `bin/deploy.sh`.
- [ ] **Step 5:** Commit "Web: tall captures scroll at full width".

### Task 7: Docs, review, release, live check

- [ ] **Step 1:** `mac/CLAUDE.md`: a "Scrolling capture" section covering the stitcher invariant, the excluded app, Esc as a temporary hotkey, the per-instance hotkey ids and the ScreenCaptureKit reminder.
- [ ] **Step 2:** Final review: architecture, design-consistency and naming agents in parallel, REPORT ONLY. Verify the findings, then fix them in one pass.
- [ ] **Step 3:** Bump `mac/VERSION` to 1.0.5, then `mac/bin/release.sh --notes "Scrolling capture: press ⌃⇧S, drag an area and scroll; SampleImages stitches one tall screenshot."` Expected: SUMMARY OK, tag mac-v1.0.5.
- [ ] **Step 4:** Live check on Pete's Mac (the test account) after Pete updates through Sparkle:
  - a long web page, a long chat and a code file;
  - Esc at selection and while scrolling;
  - a gap and its recovery;
  - ⌃⇧4 still working.
