# Scrolling capture (Mac): design

Date: 2026-12-15. Status: for Pete's approval (builder check done).

## Intent

Pete saw CleanShot X's scrolling capture and wants it in SampleImages: pick an area, scroll through something longer than the screen (a page, a chat, a document, code), and get **one tall, seamless screenshot**, uploaded like any other capture with its link on the clipboard.

**Who it's for: sharing with people** (Pete's answer). So the output is one tall image, not pieces sized for an agent. A person opening the link in a browser can scroll a tall image; agents may shrink it, and that's accepted (Copy for AI paste still carries the text).

## Goals

- A new shortcut, **⌃⇧S by default, changeable in Settings** (Pete's choice), plus a menu item, starts a scrolling capture.
- You drag out an area, then **scroll yourself** at your own pace (approach A, Pete's choice). The app grabs the area as it scrolls and stitches the frames into one image.
- A live preview shows the image growing, and shows a gap if you scrolled too fast, so you can scroll back over it.
- **Return or Done** finishes; **Esc or Cancel** discards. Finishing hands the image to the existing pipeline: OCR, tags, upload, link on the clipboard, the "Link ready" notice, the menu's Latest card.
- Works in any app, because the user does the scrolling.

## Non-goals

- The app scrolling for you (approach B). It may come later as an option.
- Windows. A handoff follows once the Mac version has proven itself on real pages.
- Horizontal scrolling, video, annotation, editing.
- Splitting long captures into agent-sized pieces.

## Anti-goals (a failure even if it technically works)

- ⌃⇧4, ⌘⇧4 or anything about today's capture changes behaviour.
- The overlay, border or preview appear in the captured image.
- The overlay gets stuck: Esc must always end it, and so must the app losing the display (sleep, display unplugged).
- A capture is uploaded with a silent gap or a duplicated band in the middle. If the stitcher can't place a frame, the user sees it before finishing.
- A new permission prompt. Screen Recording, which the app already holds for ⌃⇧4, is the only permission used. No Accessibility or Input Monitoring.

## Constraints

- **The API's limits:** an image may be at most 20,000 px on a side, 50 MP and 25 MB (`api/src/ImageProcessor.php`, `MAX_UPLOAD_BYTES`). The capture stops growing at 20,000 px tall (about 10,000 points on a Retina display), and the preview says so. It doesn't silently truncate.
- **The bundle ID, Keychain item and existing settings stay** (see the root CLAUDE.md's "Never rename").
- macOS 14+, Apple silicon, Swift 6, SwiftUI, as today. Capturing uses **ScreenCaptureKit**, which the app doesn't use yet; today ⌃⇧4 runs `/usr/sbin/screencapture -i`, which can't capture while scrolling.
- The current shortcut machinery (`GlobalHotkey`, `KeyCombo`, `ShortcutRecorder`, `AppModel.setHotkey`) handles one shortcut. A second one is needed, with the same "taken by another app" handling.

## Decided after review

- **macOS's screen-recording reminder is accepted** (Pete). Using ScreenCaptureKit makes macOS 15+ ask now and then (about monthly) whether to keep allowing screen recording; `screencapture -i` (⌃⇧4) never did. The alternative, calling `/usr/sbin/screencapture -R` per frame (3–5 fps, more gaps), was turned down.
- **Keys** (my call, Pete didn't object): while you scroll, the other app has keyboard focus and reading keys globally would need a new permission. So **Esc is registered as a temporary global hotkey for the length of the capture** and always cancels. **Done is a click** on the panel, or Return when the panel has focus. Return is not grabbed globally, so it still works in the app being scrolled. The panel is a non-activating panel that takes clicks.
- **Size cap** (my call): the capture stops growing at **min(20,000 px, 50,000,000 ÷ width px)** tall, so it never exceeds the API's 50 MP limit, with the same "longest capture" message. The unit test covers both a narrow area (20,000 cap) and a wide one (the 50 MP cap).
- **Clipboard** (my call): it goes through the ⌃⇧4 path, but a scrolling capture's link goes on the clipboard **whenever its upload finishes**, not only within ⌃⇧4's 60-second window (a 25 MB upload can take longer), unless you've copied something else since finishing.
- **Context** (my call): the capture's app and window are **those under the chosen area** when you finish picking it, whether it started from the shortcut or the menu (where SampleImages itself is frontmost).

## Approaches considered

- **A. You scroll, the app stitches (picked).** No new permissions, works in any app, and the commonest way people use this in CleanShot. Risk: scrolling too fast skips content, handled by the gap warning.
- **B. The app scrolls for you.** More consistent, but needs Accessibility permission and breaks on pages that load more as you scroll, or that scroll smoothly. Later, as an option on top of A.
- **C. Mac and Windows together.** Windows needs its own region picker too (Snipping Tool can't do this), which roughly doubles the work before anything can be tried. Windows follows A as a handoff.

## How it works (decided)

1. **Start.** ⌃⇧S or the menu's "Scrolling capture". If Screen Recording isn't granted, it shows the same message as ⌃⇧4 does today. (The capture's context is the app and window under the area; see "Decided after review".)
2. **Pick the area.** A full-screen dimmed overlay on the display under the pointer, with a crosshair; drag a rectangle. Esc cancels. The area stays on one display.
3. **Scroll.** The overlay dims everything except the area and draws a thin border around it, and **lets scrolls and clicks through to the app underneath** inside the area. A small panel beside the area shows the live preview (the stitched image so far, scaled down), the height so far, and Done and Cancel. The app's own windows (overlay, border, panel) are excluded from what ScreenCaptureKit captures.
4. **Stitch.** Frames of the area arrive from ScreenCaptureKit several times a second. Each new frame is compared with the last one accepted. If its content moved up, the rows that are new are appended. Rows that don't move between frames at the top and bottom of the area (a sticky header, toolbar or composer) are kept once, not repeated. Frames that moved down (you scrolled back) or didn't move are ignored. If a frame can't be matched to the last one (you scrolled further than the area's height between frames), the stitcher keeps what it has and the preview marks a gap. Scrolling back up until a frame matches again clears it.
5. **Finish.** Done (a click, or Return when the panel has focus) ends it; Esc cancels at any time. With a gap still showing, Done says so and asks whether to keep what's captured so far or keep scrolling. The stitched image (PNG; JPEG if the PNG would be over 25 MB) goes into the existing ⌃⇧4 path (`ingestFile`, the same source and kind as a ⌃⇧4 screenshot): OCR, tags, upload, link on the clipboard, notice, Latest card.
6. **Limits.** At 20,000 px tall (less for very wide areas, to stay under 50 MP) the capture stops growing, and the panel says "Reached the longest capture SampleImages can upload: click Done to upload it".

**Where the code goes:** the stitcher is pure image logic in `CaptureCore` (no ScreenCaptureKit, no UI) so it's unit-tested on synthetic frames. ScreenCaptureKit, the overlay and the panel live in the app target.

**Settings:** a second shortcut row, "Scrolling capture shortcut", beside today's "Capture shortcut", with the same recorder and messages. Setting it to none removes the shortcut; the menu item still works.

## Left to the builder

- The frame rate, the overlap-matching method and its thresholds, as long as the anti-goals hold and the tests below pass.
- The panel's exact look, following `DesignTokens.swift` and the menu's design language.
- OCR on very tall images: Vision may need the image in tiles. The text order must read top to bottom.
- Whether the web app's capture page shows a very tall image usably (scaled to fit width, scrolling), and fixing it if not.

## How we'll know it works

- **Stitcher unit tests** on synthetic frames: a steady scroll gives an exact image; a sticky header and footer appear once; scrolling back up and down adds nothing twice; a jump bigger than the area reports a gap; identical frames add nothing; the 20,000 px cap stops growth.
- **Live checks** (Pete's Mac, the test account): a long web page in Safari or Chrome, a long chat, and a code file in an editor, each compared by eye with the page. Plus Esc at every step, and ⌃⇧4 still working.

## Changed after the first live run (1.0.6, Pete, 2026-12-15)

- **Scrolling up works too.** The image grows at whichever end new content appears: start at the bottom of a chat and scroll up, or scroll down, back and on past the start. A sticky header and footer still appear once. (Replaces "frames that moved down are ignored": moving over what's already captured adds nothing.)
- **The preview shows the whole image**, shrunk to fit a preview about as tall as the area (280–720 pt), not just its bottom.


## Changed after Messages failed (1.0.7 and 1.0.8, Pete, 2026-12-16)

- **1.0.7:** rows match fuzzily (rendering noise passes), frames come at up to 60 a second, and a diagnostics switch saves every frame for replay.
- **1.0.8: the matcher is rebuilt.** Messages still said "Scrolled too far" almost at once. Pete's saved frames showed why: no row ever matches exactly, bubbles are shaded by screen position, a block of columns stays put while the rest scrolls, things change in place, and the app redraws in pieces (half a frame, or some columns, a frame behind). Research found image-based tools that work use registration over the whole picture, not row equality.
  - The offset now comes from vertical bands that each correlate their edge profile and vote; it's checked row by row only in the columns that agree, with rows matching by colour or by shape.
  - Half-drawn frames are held back and the next frame used instead; a gap is declared only once it's confirmed (3 frames, or the scrolling stopping).
  - The user still scrolls and Screen Recording is still the only permission. A scroll-event hint and Vision registration were considered and not needed: every move in Pete's captures that the frames can show was placed exactly.
  - Pass test: 10 of Pete's 11 Messages captures stitch with no gap; the 11th crossed a blank stretch about a frame tall in one flick, which no image matcher can measure. The Chrome reference frames still stitch byte for byte as before.
