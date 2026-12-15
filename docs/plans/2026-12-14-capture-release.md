# Capture Release (Plan 4) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (native, as for Plans 1–3c) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One command (`mac/bin/release.sh`) turns the current `main` into a notarized, stapled `Capture-<version>.dmg` on capture.sampleimages.com. The same command updates the Sparkle feed that installed copies check and the `latest.json` file that the web download page reads.

**Architecture:**
- Sparkle 2 is added to the `Capture` shell target only; CaptureCore stays free of dependencies.
- `build.sh` embeds and signs `Sparkle.framework`.
- `release.sh` builds, notarizes and staples the app, wraps it in a dmg, then signs, notarizes and staples the dmg.
- It signs the dmg for Sparkle (EdDSA) and writes a one-item `appcast.xml` and `latest.json` from the same values.
- It uploads the dmg first and the two feed files last.
- The dmg is both the download and the Sparkle update archive: one file per release.

**Tech Stack:**
- Sparkle 2.11 (SwiftPM binary target)
- `xcrun notarytool` / `stapler`
- `hdiutil`, bash, Apache `.htaccess`
- React (download page copy only)

**Spec:** `docs/specs/2026-12-14-capture-design.md`: §3 Signing, §5 "Mac app: Native Swift menu-bar app with Sparkle updates, launches at login", §6.6 download page, §7 phase 3.

## Global Constraints

- Signing identity: `Developer ID Application: MEEZER LLC (9D9QLD669R)`; bundle id `com.meezer.capturesampleimages`. Every build is signed (unchanged rule).
- Requirements: macOS 14.0 or later, arm64 only (`LSMinimumSystemVersion` 14.0, `minimumSystemVersion` "14.0" in the manifest).
- Feed: `https://capture.sampleimages.com/download/appcast.xml`. Manifest: `https://capture.sampleimages.com/download/latest.json`. Dmg: `https://capture.sampleimages.com/download/Capture-<version>.dmg`.
- Server folder: `/srv/app/capture.sampleimages.com/web/download/`. `web/bin/deploy.sh` already excludes it from `rsync --delete`; keep it that way.
- Manifest shape is fixed by `web/src/download/DownloadPage.tsx`: `{version: string, build: number, url: string, minimumSystemVersion: string, publishedAt: number}` (`publishedAt` is Unix seconds).
- Notarization credentials live only in a notarytool keychain profile. They are never in the repo, the environment or a log. The Sparkle private key lives in the login Keychain, with a backup in gitignored `credentials/`.
- Scripts are verbose (`bin/lib.sh` helpers: cyan steps, green ok, yellow warn, red fail, figlet banner) and end with `===== SUMMARY (paste back to Claude) =====`.
- Commits: subject and body only, no AI attribution.
- Don't touch the shared nginx config, the Bunny zone or the catalog site.

## Calls I made (Pete: check these while reading)

1. **One dmg for both** download and update. Sparkle 2 installs from a dmg in non-sandboxed apps, so there's no separate zip.
2. **The appcast holds only the newest release.** It's written by our script from `sign_update`'s output, not by `generate_appcast`, which wants every old archive kept locally. Sparkle only needs the newest item.
3. **No delta updates.** The app is a few MB.
4. **Updates ask before installing** (Sparkle's default prompt, which has its own "Automatically download and install" checkbox). It checks daily. The menu gets "Check for Updates…" and Settings gets "Check for updates automatically".
5. **Gentle reminders.** Capture is a menu-bar app with no Dock icon, so a scheduled check that finds an update doesn't pop a window over your work. The menu shows a notice instead: "Capture 1.0.1 is available" with an Install… button. A check you start yourself shows Sparkle's window right away.
6. **Version.** The marketing version moves from `build.sh` into `mac/VERSION`, and the first public release is **1.0.0**. The build number stays the commit count on `main`, which only goes up, so releases come from a clean, pushed `main` only.
7. **The app is notarized and stapled before it goes in the dmg, then the dmg is too** (two notarization rounds, about 2–10 minutes each). A dmg-only round would leave the installed app unstapled, so its first launch would need a network check.
8. **Sparkle's XPC services are removed** from the embedded framework. Sparkle documents them as optional for apps that aren't sandboxed, and that leaves fewer nested parts to sign.
9. **Each release is tagged** `mac-v<version>`, and the tag is pushed.
10. **The "no third-party dependencies" rule in `mac/CLAUDE.md` gets one exception, Sparkle.** The rule's reason was SwiftPM resource bundles, which a hand-assembled `.app` can't load. Sparkle is a framework copied into `Contents/Frameworks`, so that problem doesn't apply.

## Review Focus

1. **The feed points at a dmg that isn't there yet** (an upload interrupted halfway). Expect: installed apps never see a release whose dmg doesn't answer 200 with the signed length. To prevent it, `release.sh` uploads the dmg, checks it live, then uploads `appcast.xml` and `latest.json` (Task 3).
2. **Releasing a build number that isn't higher than the live one** (re-running a release, or releasing from another branch). Sparkle would silently ignore it. Expect: `release.sh` refuses before building, naming both numbers (Task 3 preflight).
3. **Notarization rejected or timing out.** Expect: the script stops and prints the submission id plus Apple's log (`notarytool log <id>`), and uploads nothing (Task 3).
4. **An update loses the Keychain token or the Screen Recording permission.** Both are tied to the code signature. Expect: after updating from 1.0.0 to 1.0.1 you stay signed in and Control-Shift-4 still works without a prompt (Task 5 live test).
5. **Cloudflare or a browser serves a stale `appcast.xml` or `latest.json`.** Expect: both files are sent with `Cache-Control: no-cache`, and the release probe sees the new version immediately (Tasks 3 and 4).

---

### Task 1: Sparkle in the app

**Files:**
- Modify: `mac/Package.swift`: dependency `.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0")`, product `Sparkle` on the `Capture` target only.
- Create: `mac/Sources/Capture/Updater.swift`
- Modify: `mac/Sources/Capture/MenuView.swift`: footer link "Check for Updates…" (between Settings… and Quit), plus the update notice.
- Modify: `mac/Sources/Capture/SettingsView.swift`: General tab toggle "Check for updates automatically".
- Modify: `mac/Sources/Capture/CaptureApp.swift` / `AppModel.swift`: own one `Updater`.
- Modify: `mac/Resources/Info.plist`: `SUFeedURL`, `SUPublicEDKey` = `__SPARKLE_KEY__`, `SUEnableAutomaticChecks` true, `SUScheduledCheckInterval` 86400.
- Create: `mac/Resources/sparkle-public-key.txt` (public key, committed).
- Create: `mac/VERSION` containing `1.0.0`.
- Modify: `mac/bin/build.sh`: read `VERSION` from `mac/VERSION`; fill `__SPARKLE_KEY__`; copy `Sparkle.framework` from the build products into `Contents/Frameworks`; `install_name_tool -add_rpath @executable_path/../Frameworks`; delete `Sparkle.framework/Versions/B/XPCServices`; sign inside-out (`Autoupdate`, `Updater.app`, the framework, then the app) with `--options runtime --timestamp`.
- Modify: `.gitignore`: `credentials/` is already ignored; nothing new.

**Interfaces:**
- Produces: `@MainActor final class Updater: NSObject, ObservableObject` with
  - `@Published private(set) var availableVersion: String?` (set by gentle reminders, cleared when the session ends)
  - `var automaticallyChecks: Bool { get set }` (proxies `SPUUpdater.automaticallyChecksForUpdates`)
  - `func checkForUpdates()` (activates the app first, because `LSUIElement` windows otherwise open behind)
  - conforms to `SPUStandardUserDriverDelegate`, with `supportsGentleScheduledUpdateReminders` true and `standardUserDriverShouldHandleShowingScheduledUpdate(_:andInImmediateFocus:)` returning `immediateFocus`.
- Produces: the built app has `Contents/Frameworks/Sparkle.framework` and the rpath `@executable_path/../Frameworks`.

Sparkle lives in the shell target, which has no unit tests. Its behaviour is proved live in Task 5 (ruling recorded in the ledger at execution).

- [ ] **Step 1: Make the Sparkle key pair (one time).** Run `.build/artifacts/sparkle/Sparkle/bin/generate_keys` (after `swift package resolve`). It stores the private key in the login Keychain and prints the public key. Write the public key to `mac/Resources/sparkle-public-key.txt`. Back up the private key with `generate_keys -x ../credentials/sparkle-private-key.txt`. Expect: a 44-character base64 public key; the backup file exists and is gitignored (`git check-ignore credentials/sparkle-private-key.txt`).
- [ ] **Step 2: Implement the Package, Info.plist, VERSION and build.sh changes above.**
- [ ] **Step 3: Implement `Updater`, the menu link, the notice and the Settings toggle.** The notice uses the existing `notice(_:action:)` in `MenuView`, with the text `"Capture \(v) is available."` and the action `"Install…"` → `checkForUpdates()`.
- [ ] **Step 4: Verify.**
  - `bin/check.sh`: all tests pass (215).
  - `bin/build.sh`: SUMMARY OK, `codesign --verify --deep --strict` OK.
  - `otool -l build/Capture.app/Contents/MacOS/Capture | grep -A2 LC_RPATH` shows `@executable_path/../Frameworks`.
  - `/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' build/Capture.app/Contents/Info.plist` prints the key.
  - `bin/build.sh --install`: the app launches; the menu shows "Check for Updates…"; Settings → General shows the toggle.
- [ ] **Step 5: Commit** `Mac: Sparkle updates (check daily, menu link, settings toggle)`.

### Task 2: Feed writers (TDD)

**Files:**
- Create: `mac/bin/release-lib.sh`: pure functions, no network.
- Create: `mac/bin/test-release.sh`: assertions; prints `release-lib: N passed` or fails.
- Modify: `mac/bin/check.sh`: runs `bin/test-release.sh` before `swift test` and adds its line to the SUMMARY.

**Interfaces:**
- Produces:
  - `xml_escape <text>`: escapes `& < > " '`.
  - `appcast_xml <version> <build> <url> <length> <edSignature> <minOS> <pubDateRFC822> <notes>`: an RSS 2.0 document, `xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"`, channel title `Capture`, one `<item>` with `<title>Capture <version></title>`, `<pubDate>`, `<sparkle:version>` = build, `<sparkle:shortVersionString>` = version, `<sparkle:minimumSystemVersion>`, `<description><![CDATA[<p>notes</p>]]></description>` (notes HTML-escaped first), and `<enclosure url length type="application/octet-stream" sparkle:edSignature>`.
  - `manifest_json <version> <build> <url> <minOS> <publishedAtUnix>`: exactly the five manifest keys, with build and publishedAt as numbers.
  - `version_gt <a> <b>`: exit 0 when build number a > b (integers).

- [ ] **Step 1: Write the failing tests** in `test-release.sh`:
  - `appcast_xml 1.0.0 412 https://capture.sampleimages.com/download/Capture-1.0.0.dmg 5242880 SIG== 14.0 "Mon, 14 Dec 2026 12:00:00 +0000" 'Fixes & <tweaks>'` passes `xmllint --noout`.
  - The same output contains `<sparkle:version>412</sparkle:version>`, `<sparkle:shortVersionString>1.0.0</sparkle:shortVersionString>`, `sparkle:edSignature="SIG=="`, `length="5242880"`, and `Fixes &amp; &lt;tweaks&gt;`.
  - `manifest_json 1.0.0 412 <url> 14.0 1797300000 | python3 -c 'import json,sys; m=json.load(sys.stdin); assert m=={"version":"1.0.0","build":412,"url":"<url>","minimumSystemVersion":"14.0","publishedAt":1797300000}'`
  - `version_gt 413 412` succeeds; `version_gt 412 412` and `version_gt 9 412` fail.
- [ ] **Step 2: Run `bin/test-release.sh`.** Expect: FAIL (`release-lib.sh` missing).
- [ ] **Step 3: Implement `release-lib.sh`.**
- [ ] **Step 4: Run `bin/test-release.sh`, then `bin/check.sh`.** Expect: `release-lib: 9 passed`; check SUMMARY OK.
- [ ] **Step 5: Commit** `Mac: appcast and manifest writers for releases`.

### Task 3: `release.sh`

**Files:**
- Create: `mac/bin/release.sh` (usage: `bin/release.sh --notes "text" [--no-upload]`; `NOTARY_PROFILE` defaults to `<notary-profile>`, the MEEZER team's existing profile).
- Modify: `.gitignore`: `mac/release/` (local output: app zip, dmg, feed files, notary logs).

**Interfaces:**
- Consumes: `bin/build.sh` (Task 1), `release-lib.sh` (Task 2), Sparkle's `sign_update` at `.build/artifacts/sparkle/Sparkle/bin/sign_update`.
- Produces: `mac/release/Capture-<version>.dmg`, `appcast.xml` and `latest.json`, uploaded to the server folder (unless `--no-upload`).

Stages, in order. Each is a cyan step with a green or red result; any failure stops the run, prints the SUMMARY with `result: FAIL` and the stage, and uploads nothing.

1. **Preflight:**
   - on `main`; the tree is clean; HEAD equals `origin/main`.
   - `xcrun notarytool history --keychain-profile "$NOTARY_PROFILE"` works.
   - `sign_update` finds the Keychain key.
   - Fetch the live `latest.json`. When it exists, `version_gt` new build > live build, and the version string differs (Review Focus 2).
2. **Build:** `bin/build.sh` (SUMMARY OK required).
3. **Notarize the app:** `ditto -c -k --keepParent` → `notarytool submit --wait --output-format json`. On anything but `Accepted`, run `notarytool log <id>`, save it to `release/notary-app.log`, print the issues and stop (Review Focus 3). Then `xcrun stapler staple` and `stapler validate` on the app.
4. **Dmg:** a staging folder holding the stapled `Capture.app` and an `Applications` symlink. `hdiutil create -volname Capture -srcfolder <staging> -fs HFS+ -format UDZO -ov`, then `codesign --sign <identity> --timestamp` on the dmg.
5. **Notarize the dmg:** the same as stage 3 (`notary-dmg.log`), then staple and validate the dmg.
6. **Gatekeeper:**
   - `spctl -a -vv -t install <dmg>` and `spctl -a -vv <app>` must both say `source=Notarized Developer ID`.
   - Then add `com.apple.quarantine` to a copy of the dmg, mount it read-only and `spctl -a -vv` the app inside: it must be accepted.
7. **Feed:**
   - `sign_update <dmg>` → `sparkle:edSignature="…" length="…"` (parse both).
   - `appcast_xml` and `manifest_json` into `release/`.
   - Check both with `xmllint` and `python3 -m json.tool`.
8. **Upload** (skipped with `--no-upload`, which ends with `result: OK (not uploaded)`):
   - `ssh mkdir -p` the folder, then `rsync` the dmg.
   - `curl -sI` the public dmg URL: it must answer 200 with a `content-length` equal to the signed length.
   - Only then `rsync` `appcast.xml` and `latest.json` (Review Focus 1).
9. **Probe:**
   - `latest.json` is served as `application/json` with `cache-control: no-cache`, and its build matches.
   - `appcast.xml` is served with `no-cache`, and `<sparkle:version>` matches.
   - `https://capture.sampleimages.com/download` still loads the app (Review Focus 5).
10. **Tag:** `git tag mac-v<version>` and `git push origin mac-v<version>`.

SUMMARY lines: version, build, dmg size, both notarization ids and results, the Gatekeeper results, each upload, each probe, the tag, the time taken.

- [ ] **Step 1: Implement `release.sh` as above.**
- [ ] **Step 2: Run the preflight failure paths.** On a dirty tree, expect `result: FAIL` at preflight naming the dirty files. With `NOTARY_PROFILE=nope`, expect FAIL at preflight with the `store-credentials` hint.
- [ ] **Step 3: Run `bin/release.sh --notes "First release" --no-upload`.** Expect:
  - Both notarizations are `Accepted`.
  - spctl says `Notarized Developer ID` three times.
  - `release/appcast.xml` and `latest.json` are valid.
  - The SUMMARY says `result: OK (not uploaded)`.
- [ ] **Step 4: Commit** `Mac: release script (notarize, dmg, Sparkle feed, upload)`.

### Task 4: Serving `/download/`

**Files:**
- Modify: `web/public/.htaccess`:
  - Inside `<If "%{REQUEST_URI} =~ m#^/download/#">`: `FallbackResource disabled`, so a missing file is a real 404, not index.html.
  - `.json` and `.xml` get `Cache-Control: no-cache`.
  - `.dmg` gets `Content-Type: application/x-apple-diskimage` (`AddType`) and `Cache-Control: public, max-age=31536000, immutable`, since file names carry the version.
- Modify: `web/src/download/DownloadPage.tsx`: under the button, the meta line becomes `Requires macOS {min} or later on Apple silicon. Open the disk image and drag Capture to Applications.`
- Modify: `web/src/download/DownloadPage.test.tsx`
- Modify: `web/bin/deploy.sh`: a probe that `/download/latest.json` is either 404 or JSON with no-cache, and never HTML.

- [ ] **Step 1: Write the failing test.** In `shows the download button from the manifest`, expect `screen.getByText('Requires macOS 14.0 or later on Apple silicon. Open the disk image and drag Capture to Applications.')`.
- [ ] **Step 2: Run `npx vitest run src/download`.** Expect: FAIL on that text.
- [ ] **Step 3: Implement the copy change, the `.htaccess` rules and the deploy probe.**
- [ ] **Step 4: Run `web/bin/check.sh` (224+ pass), then `web/bin/deploy.sh`.** Expect: all probes OK, including `/download/latest.json: 404 (no release yet)`.
- [ ] **Step 5: Commit** `Web: serve /download/ files directly; install hint on the download page`.

### Task 5: First release and a live update

- [ ] **Step 1: `mac/bin/release.sh --notes "First public release."`** (1.0.0). Expect SUMMARY OK and all probes OK.
- [ ] **Step 2: Download page.** In Browser 2, open https://capture.sampleimages.com/download. Expect "Download Capture 1.0.0", linking to `/download/Capture-1.0.0.dmg`.
- [ ] **Step 3: Install from the dmg as a user would** (Pete). Download it in the browser, open it, drag Capture to Applications (replacing the dev build), and launch. Expect: no Gatekeeper warning beyond "downloaded from the Internet"; still signed in; Control-Shift-4 works without a permission prompt (Review Focus 4).
- [ ] **Step 4: Release 1.0.1.** Bump `mac/VERSION`, commit, push, then `release.sh --notes "Update test."`.
- [ ] **Step 5: Update in place** (Pete). In 1.0.0's menu, choose Check for Updates… → Install. Expect: Sparkle downloads, verifies and relaunches as 1.0.1 (Settings shows the version); still signed in; Control-Shift-4 works.
- [ ] **Step 6: Gentle reminder.** Set `defaults write com.meezer.capturesampleimages SULastCheckTime -date 2000-01-01` on a 1.0.0 copy, or wait for a later release. Expect: the menu shows "Capture 1.0.1 is available." with no pop-up.
- [ ] **Step 7: Docs.**
  - `mac/CLAUDE.md`: replace "Left for Plan 4" with a "Releasing" section (one command, keys and where they live, the version rule, what to do when notarization fails), and record the Sparkle exception to the dependency rule.
  - Root `CLAUDE.md`: a release line.
  - Progress page: Plan 4 done.
  - Commit `Docs: releasing the Mac app`.

---

## Before Task 1: what Pete needs to do

- **Notarization profile.** No notarytool profile showed up in a Keychain search. Run `! xcrun notarytool history --keychain-profile <notary-profile>`.
  - If it lists submissions, the plan uses it.
  - If not, make one: `xcrun notarytool store-credentials capture-meezer --apple-id <LLC Apple ID> --team-id 9D9QLD669R`, using an app-specific password. Then I'll set `NOTARY_PROFILE=capture-meezer`.
  - I can't enter that password for you.
