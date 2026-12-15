# Rebrand as SampleImages at sampleimages.com: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (Pete's standing choice: native, ledger, TDD, one final review). Steps use checkbox (`- [ ]`) syntax.

**Goal:** Capture becomes SampleImages, served at sampleimages.com. The AI-image catalog moves to catalog.sampleimages.com. Nothing already pasted or installed breaks.

**Architecture:**
- Same server, three Apache sites:
  - **catalog.** serves the catalog's webroot;
  - **sampleimages.com** (and www) serves the app's web folder, with the `/i/` rewrite and the `/_api` alias;
  - **capture.** keeps serving `/i/` and `/download/`, and 301s everything else to the root.
- nginx needs no change: it passes every host to Apache (`server_name _`).
- Names change where people read them. Bundle and package IDs never change.

**Tech stack:**
- Apache on release-host.
- Cloudflare DNS: `~/development/cloudFlare/cf_lib.php`.
- The catalog: Astro, repo `petethered/sampleimageswebsite`, rebuilt by cron with `build.bash`.
- PHP API, React web app, Swift Mac app.
- The Windows app, through a handoff to its agent.

**Spec:** `docs/specs/2026-12-15-rebrand-sampleimages-design.md`. Pete's answers:
- "SampleImages", one word;
- cross-link the app and the catalog;
- shared infrastructure: "do whatever is needed".

## Global Constraints

- **The name is "SampleImages".** That's the wordmark and every visible "Capture". The company line reads "SampleImages is a service of Meezer, LLC".
- **Never change:**
  - the bundle ID and Keychain service (`com.meezer.capturesampleimages`);
  - the Velopack package ID;
  - the Sparkle key;
  - the cookie name `cap_session`;
  - the DB and server folder names;
  - anything under `capture.sampleimages.com/i/` or `/download/`.
- **Redirects are 301** and keep the path and query.
- **Every Apache edit:** back up `000-default.conf` first (`.bak-<date>`), then `apache2ctl configtest` must pass, then `systemctl reload apache2` (graceful), then probe. On failure, restore the backup and reload.
- **Each task ships and is probed live before the next.** Commits are subject and body only; `git pull --rebase` before each.
- **Analytics stay** on the public pages only.

## Review Focus

1. **A pasted `capture.sampleimages.com/i/<id>.png?t=…`** keeps answering 200 with the image, no redirect. Probed in Tasks 2 and 7.
2. **An installed Mac 1.0.3** fetches `capture.sampleimages.com/download/appcast.xml` and sees the new release. An installed Windows 1.0.0 still finds `capture.sampleimages.com/download/windows/releases.win-x64.json`. Probed in Tasks 2 and 4.
3. **An old catalog address**, e.g. `sampleimages.com/image/<id>` or `/tag/<x>/2`, 301s to the same path on `catalog.`, query kept. The app's own paths are never caught: `/`, `/terms`, `/download`, `/login`, `/assets/`, `/i/`, `/api/`. Probed in Task 2.
4. **Old email links**, e.g. `capture.sampleimages.com/verify?token=…` and `/reset?token=…`, still land on the working page after redirecting, token intact. Probed in Task 2.
5. **Mac update to the renamed build** keeps the sign-in and the macOS permissions. Checked on Pete's Mac in Task 4.

---

### Task 1: Catalog at catalog.sampleimages.com

**Files:**
- Server: `/etc/apache2/sites-available/000-default.conf` (new catalog vhost).
- Catalog repo (`~/development/sampleimages`): `astro.config.mjs` (`site`), `src/layouts/Layout.astro` (canonical base and Plausible `data-domain`), and its footer (link to the app).

- [ ] **Step 1: DNS.** Add a proxied `CNAME catalog → sampleimages.com` with `cf_lib.php` (read it first for the call). Expected: `dig +short catalog.sampleimages.com` answers Cloudflare IPs.
- [ ] **Step 2: Apache.** Add a `*:8011` vhost `ServerName catalog.sampleimages.com`, a copy of the `sampleimages.com` one: same webroot, `<Directory>`, and the Plausible `/js2` and `/api2` proxies. Back up, configtest, reload.
  - Expected: `curl -sI https://catalog.sampleimages.com/` answers 200 with the catalog's HTML.
  - Expected: `/image/<id>` (one real id from `sitemap-0.xml`) answers 200.
- [ ] **Step 3: Catalog repo.**
  - Set `site` and the canonical base to `https://catalog.sampleimages.com`, and `data-domain` to `catalog.sampleimages.com`.
  - Add a footer link: "SampleImages: screenshots your remote Claude can see" → `https://sampleimages.com`.
  - Commit and push. On the server, run `build.bash` once by hand, or wait for the cron run and read its log.
  - Expected: the live catalog's `<link rel="canonical">` and `sitemap-0.xml` use `catalog.sampleimages.com`.
- [ ] **Step 4: Pete.** In Plausible, rename the site `sampleimages.com` to `catalog.sampleimages.com` (that keeps the catalog's history), then add a new site `sampleimages.com` for the app. ⚠️ Pete's action. Until it's done, app visits count under whichever site has that domain.
- [ ] **Step 5: Commit** the plan ledger and the progress page.

### Task 2: The app at the root; capture. redirects

**Files:**
- Server: `000-default.conf` (the root vhost).
- `api/config/baseConfig.php` (`WEB_URL`), `api/webroot/index.php` (CORS origins).
- `api/tests/Integration/ImageEndpointTest.php`, `EmailFlowTest.php` (hosts).
- `web/src/public/head.ts` (`SITE`), `web/public/.htaccess`, `web/public/sitemap.xml`, `web/public/robots.txt`.
- `web/bin/deploy.sh` (`SITE` and the probes), `web/bin/publish-windows.sh` (`SITE`), `mac/bin/release.sh` (`SITE`, used from Task 4).
- Web tests that assert the host (fixtures, head tests).

**Order:** the catalog redirects must be in place before the root vhost flips, and the capture. redirect must come after the root serves the app.

- [ ] **Step 1: Failing tests.**
  - API: an image link, the verify email and the welcome email use `https://sampleimages.com`.
  - Web: `headFor(...)` gives the canonical `https://sampleimages.com/terms` and Plausible `data-domain="sampleimages.com"`.
  - Run `api/bin/check.sh --remote` and `web/bin/check.sh`. Expected: those tests FAIL.
- [ ] **Step 2: Code.**
  - `WEB_URL = https://sampleimages.com`.
  - CORS allows both `https://sampleimages.com` and `https://capture.sampleimages.com`.
  - `SITE` and sitemap/robots hosts become sampleimages.com.
  - `.htaccess` gains:
    - **on host `sampleimages.com`:** 301 `^(_astro|image|tag|tags|small|pagefind)/`, `^sitemap-(index|[0-9]+)\.xml$` and `^(mark\.svg|logo\.png|og\.png|wheel\.png)$` to `https://catalog.sampleimages.com/$0`;
    - **on host `www.sampleimages.com`:** 301 everything to the apex;
    - **on host `capture.sampleimages.com`:** 301 everything except `^(i|download|api)/` (and `download` itself) to `https://sampleimages.com/$0`. This block ships **commented out** until Step 5.
  - Expected: both checks PASS.
- [ ] **Step 3: Apache root vhost.**
  - Back up the config.
  - `sampleimages.com` gets `ServerAlias www.sampleimages.com`, and `DocumentRoot` + `<Directory>` set to `/srv/app/capture.sampleimages.com/web/`.
  - Add the `/_api` alias and its `<Directory>`, plus `RewriteRule ^/i/ /_api/index.php [PT,L]`, copied from the capture. vhost.
  - Drop the catalog's Plausible proxies from this vhost (they moved in Task 1).
  - configtest, reload.
- [ ] **Step 4: Deploy the API and web, then probe.** `api/bin/deploy.sh`, then `web/bin/deploy.sh`, whose `SITE` is now `https://sampleimages.com`. New deploy.sh probes:
  - `/` without a cookie is the homepage;
  - `/image/<real id>` answers 301 to `catalog.`;
  - `/download/latest.json` answers 200 on both hosts;
  - `capture.sampleimages.com/i/<a real shared capture>` answers 200 with an image;
  - `https://sampleimages.com/i/<same>` answers 200 too.

  Expected: all OK, and a sign-in on sampleimages.com works (test@example.com, in Pete's browser if he's there; otherwise a session cookie from `/api/login` with curl).
- [ ] **Step 5: Switch on the capture. redirect.** Uncomment the block, deploy. Probes:
  - `capture.sampleimages.com/terms` answers 301 to `https://sampleimages.com/terms`;
  - `capture.sampleimages.com/verify?token=x` answers 301 with the query kept;
  - `capture.sampleimages.com/i/…` answers 200;
  - `capture.sampleimages.com/download/appcast.xml` answers 200;
  - `capture.sampleimages.com/download/windows/releases.win-x64.json` answers 200;
  - `capture.sampleimages.com/api/me` answers 401, not 301.

  Then purge Cloudflare's cache for both hosts.
- [ ] **Step 6: Commit** (code was committed per step), and update the ledger and the progress page.

### Task 3: The name, on the web, in emails and in the legal pages

**Files:**
- Everything in `web/src` that shows "Capture" to a person: wordmark, titles in `pages.tsx`, the public pages, app shell, auth pages, download card, `aria-label`s.
- `web/index.html` and `public.html` (`<title>`), `web/public/manifest` (if present), `web/video/og.html` → `public/og-image.png`.
- `api/config/baseConfig.php` (`MAIL_FROM` display name), `api/presenter/email/*.twig` (subjects, layout footer).
- `TermsPage.tsx`, `PrivacyPage.tsx` (the service name; "Last updated" moves to the ship date; snapshot updated on purpose).
- `PublicFooter.tsx`: the catalog link ("The AI image catalog" → `https://catalog.sampleimages.com`).
- Tests asserting the old strings.

- [ ] **Step 1: Find every user-visible "Capture".** `git grep -n "Capture" -- web/src api/presenter api/config`. Classify each hit as text a person reads (change it) or an identifier (`CaptureTile`, `capture.`, `cap_session`; keep it). Write the list into the ledger.
- [ ] **Step 2: Update the tests first.**
  - The h1 map in `pages.test.tsx` stays the same, except `/download`: "Download SampleImages".
  - Titles end "· SampleImages".
  - Email subjects: "Confirm your email for SampleImages", "Welcome to SampleImages", "Your SampleImages password was changed".
  - The footer has a catalog link.
  - Legal: "SampleImages is a service of Meezer, LLC".

  Expected: they FAIL.
- [ ] **Step 3: Change the text.** Re-render `og-image.png`. Expected: `web/bin/check.sh` and `api/bin/check.sh --remote` PASS. Update `check.sh`'s heading list and `deploy.sh`'s download probe to "Download SampleImages".
- [ ] **Step 4: Deploy both, probe, and look.** Screenshot the live home, terms and download pages at 1440 px. Expected: no "Capture" left as a product name. Pete reads the legal passages that changed before this deploy.
- [ ] **Step 5: Commit**, then update the ledger and the progress page.

### Task 4: Mac app as SampleImages (release 1.0.4)

**Files:**
- `mac/Resources/Info.plist`:
  - `CFBundleName`/`CFBundleDisplayName` = SampleImages;
  - `SUFeedURL` = `https://sampleimages.com/download/appcast.xml`;
  - the bundle ID is **unchanged**.
- `mac/Sources/CaptureCore/Settings/AppSettings.swift` (`defaultWebBase`), `RemoteImageFetcher.swift` (User-Agent `SampleImages/1.0 (+https://sampleimages.com)`).
- Visible strings: `MenuView.swift` header, the Settings window title, the HUD, alerts, `AppModel` messages.
- `mac/bin/build.sh`, `make-dmg.sh`, `release.sh`, `release-lib.sh`, `test-release.sh`:
  - app bundle name, dmg name `SampleImages-<v>.dmg`, volume name, `SITE`;
  - the dmg background art if it says Capture.
- `mac/VERSION` = 1.0.4.

- [ ] **Step 1: Spike, can Sparkle install over a renamed bundle?**
  - Build `SampleImages.app` 1.0.4 with a local appcast (`file://` or a localhost server).
  - Install it over a copy of `/Applications/Capture.app` 1.0.3 in a temp folder.
  - Check what Sparkle leaves (name, path, Keychain token, permissions).
  - Rule in the ledger: rename the bundle, or keep `Capture.app` with display name SampleImages.
  - Expected: a clear yes or no, with the folder listing as evidence.
- [ ] **Step 2: Failing tests.**
  - `AppSettingsTests`: the default web base is `https://sampleimages.com`.
  - `test-release.sh`: dmg and feed URLs are on sampleimages.com, the dmg is named SampleImages-<v>.dmg, and the appcast title is "SampleImages <v>".

  Expected: they FAIL.
- [ ] **Step 3: Change it.** Expected: `mac/bin/check.sh` PASS. `build.sh --install`, then screenshot the menu (`screencapture -l`). Expected: it reads SampleImages, and still opens on the left and right click.
- [ ] **Step 4: Release.** Bump `VERSION`, commit, push, then `bin/release.sh --notes "Capture is now SampleImages."`. Expected: `result: OK`; the feed is live on both hosts.
- [ ] **Step 5: Pete updates his Mac** from 1.0.3 (Settings → General → Check now…). ⚠️ Pete's action. Expected: the app is named SampleImages and still signed in; ⌃⇧4 still works (the Screen Recording permission kept).

### Task 5: Windows handoff

**Files:** `windows/docs/API-CHANGES.md` (new item 4).

- [ ] **Step 1: Write item 4** for the Windows agent:
  - product, tray, installer and Start-menu names → SampleImages;
  - `VelopackUpdates.FeedUrl` and `AppSettings.WebBase` → sampleimages.com, while the old feed address keeps working;
  - User-Agent string;
  - the package ID stays;
  - installer names become `SampleImages-<v>-<arch>-Setup.exe`, and `latest-windows.json` URLs move to sampleimages.com.

  Update `web/bin/publish-windows.sh` to accept either installer name prefix.
  - Test: the script's name check takes `SampleImages-1.0.1-x64-Setup.exe`. Expected: a dry run against a fake release folder passes.
- [ ] **Step 2: Commit and push.**

### Task 6: Video, screenshots, and docs

**Files:**
- `web/video/walkthrough.html` and `terminal.html` (names), re-rendered with `web/video/render.sh`.
- `web/public/media/shots/*` (reshoot after Task 4).
- `CLAUDE.md`, `web/CLAUDE.md`, `api/CLAUDE.md`, `mac/CLAUDE.md` (hosts and name; the identifiers that stay, and why).
- The progress page.

- [ ] **Step 1: Re-render the walkthrough** with the new name. Expected: `render.sh` SUMMARY OK; look at three frames.
- [ ] **Step 2: Reshoot the three screenshots** with the test account. ⚠️ Pete signs the Mac app into test@example.com and back out again. Delete the demo captures afterwards. Expected: `mac-menu.png`, `web-library.jpg` and `terminal.png` show SampleImages and none of Pete's data.
- [ ] **Step 3: Docs:** the new hosts, the alias rules, the identifiers that never change and why. Deploy the web.

### Task 7: Final review and live sweep

- [ ] **Step 1: Run the review subagents** in parallel, REPORT ONLY: architecture, design-consistency, naming, plus the PHP agents. Verify their findings and fix them in one pass.
- [ ] **Step 2: Live sweep of the Review Focus list**, all five, plus the four sites:
  - root: homepage, terms, privacy, download, login;
  - catalog. home and an image page;
  - capture. redirects and passthroughs;
  - api. health.

  Expected: a SUMMARY block, all ok.
- [ ] **Step 3: Report to Pete** with screenshots, the rulings and the deferred minors.
