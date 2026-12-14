# Capture (capture.sampleimages.com) — Design

Date: 2026-12-14 · Status: draft for approval

## 1. Intent and why

Pete often works with Claude over SSH, where a screenshot can't be pasted. Capture turns every
screenshot into a URL that a remote Claude session (or curl) can fetch, without changing how
screenshots work on the Mac. Around that core sit: a searchable archive (OCR text, where the
capture came from, what's in it), a web interface, and later a background record of the
clipboard.

The service will eventually replace the AI-image catalog at sampleimages.com (repo
`petethered/sampleimages.com`). For now everything lives at **capture.sampleimages.com** (web)
and **api.sampleimages.com** (API). The catalog site is not touched.

## 2. Goals, non-goals, anti-goals

**Goals**
- Cmd-Shift-4 works exactly as before. The screenshot is also uploaded and gets a URL.
- **Control-Shift-4** shows the same crosshair. When the upload finishes, the URL goes on the clipboard.
- A menu-bar window lists recent captures. Clicking a thumbnail copies the **image**, and three
  buttons copy the URL, the share URL, or a block ready for pasting to an AI.
- A web app where you can search captures by OCR text, tags, source app, window and date.
- Multi-user from the start. Signup is gated by an invite code that is checked on the server.
- Text data is encrypted per user at rest.
- Later phase: clipboard history recorded in the background and viewed on the web.

**Non-goals (v1)**
- Replacing Pete's clipboard app (Paste). Capture's clipboard phase records only and has no
  clipboard-picker UI.
- Server-side AI image description (a later phase; v1 tagging is on-device).
- Windows, iOS or a browser extension.
- End-to-end encryption, where the server can't read the data (rejected: it breaks search).

**Anti-goals: a failure even if everything else works**
- A link copied to an SSH session that doesn't fetch. That includes redirect chains that trip up
  Claude's web fetch, links that expire within a few days, and a link copied before its upload
  finished.
- Anything that changes the native screenshot behaviour (moving, renaming or deleting the
  user's files).
- A private image reachable by guessing or enumerating.
- A clipboard recorder that captures passwords.

## 3. Constraints (found during research)

- **Server:** `release-host` (Ubuntu 24.04, 8 cores, 31 GB). Apache plus PHP 8.3-FPM, nginx,
  Redis and memcached are all running. PHP has sodium, imagick and gd. Tesseract is **not**
  installed (and isn't needed: OCR runs on the Mac). Access is
  `ssh -i <ssh-key> deploy@release-host` (sudo). The key is copied from
  `<ssh-key>` into the gitignored `credentials/` folder.
- **Reference app:** `/srv/app/recentaudiobook.com`, built with Flight (micro-framework) and a custom
  `phpLib/framework` (`mod_master`, `mod_db`, `mod_cache`, `mod_redis`, `mod_query`, `mod_template`/Twig)
  and models in `phpLib/model`. API responses go through `\API::error()` / `\API::good200()`, and
  auth goes through `apiResolveUser()` (sessionId / apiKey). CLI output uses `figlet()`. Docs live
  in `CLAUDE.md`, `API.md`, `DATABASE.md`, `CONFIG.md` and `UTILITIES.md`, plus `swagger.yaml`.
  Its configuration, keys included, lives in a private config file. Follow the
  same convention.
- **MySQL** is on a separate host (`<db-host>`). Create a new database, `capture`.
- **Storage:** the Backblaze B2 bucket `meezer-sampleimages` is **allPrivate**. Credentials are in
  `b2.txt` (moves to `credentials/`). The Bunny CDN is `https://sampleimages.b-cdn.net`. Its zone also serves the catalog,
  so **don't change the zone's settings**.
- **DNS:** sampleimages.com is on Cloudflare. `capture.` and `api.` already resolve, proxied
  through Cloudflare. Tools are in `~/development/cloudFlare` (`cf_lib.php`).
- **Signing:** Developer ID Application "MEEZER LLC (9D9QLD669R)". Notarization uses a
  keychain profile (see `~/development/uninet/docs/BUILDING.md`).
- **GitHub:** private repo under `petethered`. Commits have a subject and body only, with no AI
  attribution.

## 4. Approaches considered

**Overall stack.** One sensible way: a PHP Flight API following recentaudiobook, a React
app, and a native Swift menu-bar app. A Node/TypeScript API was rejected because the server and
the reference app are PHP, and Pete pointed at recentaudiobook as the pattern. An Electron
Mac app (as in uninet) was rejected because a menu-bar utility should be small, and native Vision
OCR, the pasteboard and global hotkeys are first-class in Swift.

**Image links.** This was the open choice:

1. **Short links served by our server (CHOSEN).** `https://capture.sampleimages.com/i/{id}.png`,
   with `?t={token}` when private. The server checks share state or token and streams the bytes. Links are short,
   can be revoked instantly, can last any length of time, the share toggle applies to existing links, and
   there's no redirect.
   Cost: every view hits PHP. Shared images can be cached at Cloudflare.
2. Bunny signed URLs pointing straight at the CDN. Fastest, with no server load. Rejected: the links are long,
   can't be revoked, share changes don't reach links already copied, they need token auth on a zone shared
   with the catalog, and the URL path leaks the user ID and date.
3. B2 download-authorization tokens. Rejected: they last at most 7 days.

Pete picked 1, after confirming it is safe against enumeration (§6.3).

## 5. Decisions made with Pete

| Topic | Decision |
|---|---|
| Users | Multi-user from day one. There's a signup page, but the server requires the invite code `<invite-code>`. The code is never in the React bundle. |
| Image privacy | A **per-user setting**. Default: private (signed links). It can be switched to "share all by default". **It applies only to new uploads**: each capture stores `shared` at upload, and flipping the setting never changes existing captures (Pete, after the builder check). |
| Encryption | One data key per user, encrypted with a server master key (envelope encryption). This protects against a stolen database dump, not a breach of the web server. |
| Context | Where the capture came from (app, window title, browser tab URL, time, display) **and** what's in it (OCR text, automatic tags and objects). Plus the user's own tags and notes. |
| Search | Decrypt the user's text in PHP and match in memory. A search index can come later if needed. |
| Mac app | Native Swift menu-bar app with Sparkle updates, launches at login. |
| Clipboard | **Images: phase 1, as the primary capture source** (Pete, 2026-12-14). Text: a later phase. Both skip concealed or transient items (password managers), skip excluded apps, and skip what the app wrote itself. |
| B2 layout | `capture/{userId}/YYYY-MM-DD/{captureId}.{ext}` (server-side only, never in links). |
| Menu-bar click | Clicking a thumbnail copies the **image** (keeps the local workflow). The URLs come from buttons. |
| Control-Shift-4 | Same crosshair as Cmd-Shift-4. The URL is copied once the upload succeeds. |
| Signed-link lifetime | 30 days. |
| Web | A React app talking only to the PHP API. |
| Accounts | **Real self-service accounts**: signup with invite code, email verification, forgot-password, change password, account deletion. Email goes through **Postmark** from `sampleimages.com`. DKIM (`20261214180831pm._domainkey`) and Return-Path (`pm-bounces` → `pm.mtasv.net`) were added in Cloudflare on 2026-12-14, and Pete verified the domain in Postmark the same day. It's ready to send as `@sampleimages.com`. |
| Revoking a link | *My call:* each capture has a `linkVersion` that's part of the private-link HMAC. "Revoke private links" bumps it, killing every private link already handed out for that capture only. |
| Formats | *My call:* links always serve PNG or JPEG. HEIC and TIFF uploads get a PNG copy made at upload (imagick) and stored next to the original. The original can still be downloaded from the web detail view. |
| Host names | capture.sampleimages.com (web, plus the `/i/` image links) and api.sampleimages.com (API). |

## 6. The design

### 6.1 Components

```
Mac app (Swift) ──HTTPS──▶ api.sampleimages.com (PHP Flight) ──▶ MySQL `capture` (encrypted text)
   │  Vision OCR/tags                     │                └──▶ B2 meezer-sampleimages (images)
   │  watches screenshot folder           └──▶ Redis (rate limits, cache)
   │  hotkey Ctrl-Shift-4
React app (capture.sampleimages.com) ──▶ same API
Image links capture.sampleimages.com/i/{id} ──▶ PHP image endpoint ──▶ Bunny CDN (pulls B2) ──▶ bytes
```

`/i/` on capture.sampleimages.com is served by the same PHP codebase (an Apache rewrite to the
API app). Everything else on capture.sampleimages.com is the static React build.

### 6.2 Mac app

**Capturing**

Finding from 2026-12-14: on Pete's Mac, **Cmd-Shift-4 is remapped to "Copy picture of selected area to the
clipboard"** (symbolic hotkey 31 is bound to ⌘⇧4, and 30, "save as file", is disabled; ⌘⇧3 is set up the same way). Screenshots never
hit disk, so the clipboard is the **primary** source. The folder watcher is a secondary source, for
users whose screenshots save to a file.

- **Clipboard image watcher (primary, phase 1):** poll `NSPasteboard.general.changeCount` (about every 0.3 s,
  which is cheap). When it changes and the pasteboard holds an image (`public.png`, `public.tiff`, file URL of an image),
  capture it. Skip items carrying `org.nspasteboard.ConcealedType`, `TransientType` or
  `AutoGeneratedType`, items from excluded apps, and **items the app wrote itself**. Thumbnail clicks and copied
  URLs carry a private pasteboard type (`com.meezer.capturesampleimages.self`), and the app also remembers the
  `changeCount` it produced. Dedupe by content hash so the same image re-copied (for example from Paste's history) doesn't
  upload again. Record the frontmost app as the source. Pasteboard images can't be told apart reliably
  as screenshots versus copied images, so every new clipboard image is captured, which is what Pete asked for. A screen-sized
  image appearing while `screencaptureui` was active is tagged `screenshot`. Anything else is tagged `clipboard`.
- **Folder watcher (secondary):** read the screenshot location (`defaults read com.apple.screencapture location`,
  default `~/Desktop`), and re-read it if it changes. Watch it with FSEvents. A new file counts as a screenshot when
  `kMDItemIsScreenCapture` is set, or failing that when it matches the localized screenshot filename pattern. Wait until the file has
  stopped growing. **Never move, rename or delete it.** It doesn't run when `target = clipboard`, or when the screenshot shortcuts
  that save to file are disabled, as on Pete's Mac.
- **Control-Shift-4:** a global hotkey (changeable in Settings) runs `/usr/sbin/screencapture -i <app
  cache dir>/<id>.png`, which writes to the app's own cache, never to the clipboard or the screenshot folder. When the upload succeeds, it puts the URL
  on the clipboard (marked as self-written, so it isn't captured again) and shows "✓ Link copied". On failure, it shows "⚠ Upload failed:
  retry" and leaves the clipboard alone. Esc in the crosshair cancels with no upload. Which URL it copies is a setting: default link
  (initially), share link, or AI paste block. The first use triggers the Screen Recording permission. If it's denied,
  show where to enable it. The clipboard watcher works without it.
- **Analysing (on device, before upload):** Vision `VNRecognizeTextRequest` (accurate) gives the OCR text.
  `VNClassifyImageRequest` gives tags above a confidence threshold. The frontmost app, window title and
  browser tab URL are recorded at capture time (browser URL through Apple Events for Safari and Chrome-family
  browsers; asks for Automation permission, skipped if denied). Also the display and pixel size.
- **Uploading:** multipart POST of the image plus a JSON block with the context. The queue persists on disk
  and retries with backoff. Uploads happen in order and survive a restart. Each row shows ⟳ / ✓ / ⚠.

**Menu-bar window**

```
┌─ Capture ──────────────────── 🔍 search… ─┐
│ [thumb]  [ Copy URL ]                     │
│          [ Copy share URL ]               │
│          [ Copy for AI paste ]            │
│          Terminal · 2 min ago  ✓          │
├───────────────────────────────────────────┤
│ … (last 20, scrollable)                   │
├───────────────────────────────────────────┤
│ Open web app · Pause capture · Settings   │
└───────────────────────────────────────────┘
```

- **Thumbnail click:** copies the image (PNG) to the pasteboard.
- **Copy URL:** the user's default link. This is the signed private link, or the public link if
  "share all by default" is on.
- **Copy share URL:** marks the capture shared (an API call) and copies the public link.
- **Copy for AI paste:**
  ```
  Screenshot (Terminal — "ssh user@host", 2026-12-14 09:57):
  https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png?t=…
  Text in image: "Error 502 Bad Gateway …"   (trimmed to ~500 chars)
  Tags: terminal, error message
  ```
- URL buttons are disabled until the upload succeeds. Search filters the local cache by OCR text and tags.
- The local cache keeps metadata for recent captures plus thumbnails, in Application Support.
- **Settings:** account (sign in, sign out), hotkey, what Ctrl-Shift-4 copies, pause, launch at login.
- **Signing in:** email and password in the app. The API returns a per-device API token, stored in the Keychain.

### 6.3 Image links and enumeration safety

- `captureId` is a public ID made of 16 random base62 characters from a CSPRNG (≈95 bits). It's separate
  from the auto-increment primary key and contains no counter, user ID or date.
- **Private link:** `/i/{id}.{ext}?t={token}`. The token is an HMAC-SHA256 (server secret) over
  `id|linkVersion|expiry`, truncated and base64url-encoded, with the expiry embedded. Lifetime is 30 days. Bumping
  `linkVersion` ("Revoke private links") invalidates every outstanding private link for that capture.
- **Public link:** `/i/{id}.{ext}`, valid while the capture is marked shared.
- **Resolution:** look up the ID, check it isn't deleted, then check it's shared or has a valid token. Fetch from
  Bunny (`sampleimages.b-cdn.net/capture/...`, with the server authenticating as the zone requires;
  see §8), and stream it with the right Content-Type. Public responses are `Cache-Control: public` so
  Cloudflare caches them. Private responses are `private, max-age` up to the token's expiry. Unsharing or deleting
  purges the Cloudflare URL.
- **Failures:** missing, private without a token, expired and deleted all give **the same 404**, with the same
  body and no timing difference.
- **Rate limits:** 404s are rate-limited per IP in Redis (and optionally by a Cloudflare rule). No endpoint
  lists images without auth.

### 6.4 API (api.sampleimages.com)

Follows recentaudiobook's patterns, response helpers, `apiResolveUser()`-style auth and swagger.yaml.
Endpoints (names are indicative):

- `POST /api/signup`: email, password, invite code (checked against a server constant; a wrong code
  gets a generic error). Sends a verification email. An unverified account can log in, but its uploads are
  held until it's verified (exact rule left to the builder).
- `POST /api/verify`, `POST /api/password/forgot`, `POST /api/password/reset` (single-use token, expires
  in 1 hour), `POST /api/password/change`, `DELETE /api/account` (requires the password, then deletes
  all B2 objects and rows). `POST /api/login` gives a session for the web.
  `POST /api/device` gives an API token for the Mac app.
- `POST /api/capture`: multipart upload of the image plus context JSON. Returns the ID, default URL, share URL
  and private URL.
- `GET /api/captures?q=&from=&to=&app=&tag=&cursor=` lists and searches captures.
- `GET /api/capture/{id}` returns one capture. `PATCH` updates tags, notes and shared. `DELETE` deletes it.
  `POST /api/capture/{id}/revoke` bumps `linkVersion`.
- `GET/PATCH /api/settings`: `shareByDefault`, among others.
- `GET /i/{id}`: the image endpoint (§6.3), served on the capture host.

Upload limits: 25 MB, PNG, JPEG, HEIC and TIFF. Store the original bytes as uploaded. For HEIC and TIFF, also store a PNG copy, which links serve. Generate a thumbnail
(imagick, roughly 400px WebP) and store it next to the original in B2.

### 6.5 Data and encryption

- **Tables:**
  - `user`: id, email (plaintext, for login), password hash (`password_hash`), wrapped data key,
    emailVerified, created.
  - `userEmailToken`: verification and reset tokens, hashed, with purpose and expiry.
  - `userToken`: per-device API tokens, hashed.
  - `capture`: id, publicId, userId, createdAt, sizeBytes, width, height, mime, b2Key, displayB2Key (the PNG copy, nullable), shared,
    linkVersion, deleted, kind (`screenshot` | `clipboard` | `clipboardText`), contentHash (for dedupe), plus `encContext`, an encrypted blob.
  - `userSetting`.
- **Encryption:** each user gets a random 32-byte data key at signup. It's stored wrapped with
  `sodium_crypto_secretbox` under the master key (a constant in baseConfig, following the project's
  convention). Text fields are `sodium_crypto_aead_xchacha20poly1305_ietf` with the capture ID as associated
  data, so a blob can't be moved to another row. The encrypted fields are OCR text, tags, app, window, URL,
  user notes, user tags and the original filename. Searchable plaintext is limited to dates, size and shared.
- **Search:** load the user's capture rows within a date window, decrypt them, and match case-insensitive
  substrings across fields. Cache decrypted pages briefly in memory only. Never write decrypted
  text to Redis or memcached.
- **Images in B2 aren't encrypted by us.** The bucket is private and access goes through §6.3.

### 6.6 Web app (capture.sampleimages.com)

React + Vite + TypeScript, built to static files and served by Apache.
- **Pages:** sign up (with invite code), verify email, log in, forgot and reset password, a capture grid (newest first, infinite scroll), a search bar
  with filters (date, app, tag, shared), and a detail view (big image, OCR text, context, tags, notes,
  the same three copy buttons, share toggle, delete), plus settings (share by default, devices and tokens, password, delete account), plus a
  **download page** for the signed Mac app. The detail view also has "Revoke private links" and "Download original".
- **Emails:** sent through Postmark from `sampleimages.com` (verification, password reset, password changed).
  Templates in Twig, following recentaudiobook's EMAIL.md cautions.
- **Design:** the visual style is left to the builder. The page should feel like a fast personal tool, not a marketing site.

### 6.7 Clipboard text history (later phase)

Clipboard **images** are captured from phase 1 (§6.2). This later phase adds **text**: the same watcher. It skips items carrying
`org.nspasteboard.ConcealedType`, `TransientType` or `AutoGeneratedType`, items from excluded apps, and
items the app copied itself. Text is uploaded as a capture with `kind = clipboardText` (no image), and the text
goes into the same encrypted context fields. Clipboard items are browsed on the web. There's no picker UI,
because Paste stays in use.

### 6.8 PHP code rules and review

**Database access (the team's database rules, followed here):**
- Go only through `$master->db->master_single / master_row / master_multi / master_do($query, $params)`.
- **Every value is a bound `?` placeholder.** No string interpolation or concatenation of values into SQL, ever,
  including IDs that are "known" integers.
- Dynamic identifiers (ORDER BY column, sort direction, table names) come only from a hard-coded allow-list
  map. LIMIT and OFFSET are bound or `(int)`-cast from validated input.
- `IN (...)` lists are built as `implode(',', array_fill(0, count($ids), '?'))` with the values bound.
- Write the query as a separate `$query = "...";` variable, then make the call (the preferred style in DATABASE.md).
- utf8mb4 with `utf8mb4_unicode_ci`, timestamps as BIGINT unix seconds, soft deletes where the docs call for them.
  `DATABASE.md` in this repo documents every table.
- Other input goes through `$main->query->safe()`. Output in Twig is auto-escaped. The React app never uses
  `dangerouslySetInnerHTML` on user or OCR text.

**Review agents** (committed to `.claude/agents/`, and run in the single final review pass alongside
the architecture, design-consistency and naming reviewers):
- `php-code-reviewer`: adapted from `~/development/transcode.panda/.claude/agents/php-code-reviewer.md`.
  It drops the Laravel/Symfony framing and checks this project's rules: the DB rules above, the
  `$master` pattern, `\API::error/good200`, the `apiResolveUser` auth on every non-public route, `figlet()`
  output in CLI tools, no `?>`, swagger.yaml updated, and the crypto rules (§6.5: AEAD with capture ID as associated data,
  no decrypted text in cache, keys never logged). It also checks the image-link rules (§6.3: identical 404s, constant-time
  token compare with `hash_equals`). It reports only.
- `php-static-analysis`: runs the tools and triages their output. It reports only:
  - `php -l` on every changed file
  - **PHPStan** (level 8, baseline allowed for the copied framework)
  - **Psalm `--taint-analysis`**, to trace user input reaching SQL, HTML, shell or file sinks, which catches injection the
    regex rules miss
  - a grep gate that fails on SQL built with `.`/`"{$`/`sprintf` near `master_*` calls

  PHPStan and Psalm are Composer dev dependencies, run locally and in the deploy script, and they are not deployed to the server.

## 7. Phases and timeline

| Phase | Work | Estimate |
|---|---|---|
| 0 | Repo, `credentials/`, server folders, Apache vhosts, TLS through Cloudflare, `capture` database, framework skeleton, encryption layer | ~1 day |
| 1 | API (signup, login, device tokens, upload, list, search, settings, `/i/` endpoint). Mac app (clipboard image watcher, folder watcher, Vision, upload queue, menu-bar window, three buttons, Ctrl-Shift-4) | ~3.5 days |
| 2 | Web app (auth, grid, search, detail, share, revoke and delete, settings). Self-service accounts (verification, reset, deletion, Postmark emails) | ~3 days |
| 3 | Signed and notarized build, Sparkle appcast hosted on capture.sampleimages.com, public download page, launch at login | ~1 day |
| 4 | Clipboard text history | ~1 day |
| Later | Server-side AI descriptions, a `capture latest` command on the server, a full-text index, moving to sampleimages.com | — |

## 8. Left to the builder

- Whether to copy the recentaudiobook framework (`phpLib/framework`) or vendor a trimmed version.
- **Apache and nginx routing for the two new host names.** recentaudiobook's vhost isn't in
  `sites-enabled` under its own name, so find how existing sites are routed (Apache on :8011 behind
  nginx and Cloudflare) and match it.
- **How the server reads from the private bucket through Bunny.** Check whether the zone already pulls
  from private B2 (a 401 at the CDN root suggests origin auth or token auth). If the PHP endpoint can't
  fetch through Bunny without changing zone settings, it reads from B2 directly with the app key (and caches
  in Cloudflare). **Don't change the Bunny zone.**
- Deployment method (matching `deploy_recentaudiobook` is preferred).
- Exact thresholds (Vision tag confidence, rate-limit numbers, OCR trim length), thumbnail size and the
  visual design.
- The Postmark server and API token: create a server for sampleimages.com in Pete's Postmark account
  (recentaudiobook already uses Postmark), or ask Pete for the token.
- The minimum macOS version (proposed: macOS 14 for MenuBarExtra and modern Vision).
