# Rebrand Capture as SampleImages, at sampleimages.com: design

Date: 2026-12-15 · Status: for Pete's review

## Why

Capture becomes **SampleImages** and moves from capture.sampleimages.com to the root,
**sampleimages.com**. The AI-image catalog that lives there today moves to
**catalog.sampleimages.com**. This comes before the public app repos (resume / GitHub
profile), so they go out under the final name. The split itself is a later, separate plan:
real history, cleaned; all rights reserved; repo names follow the new name.

## Goals

1. The catalog keeps working at catalog.sampleimages.com, and its old addresses
   (sampleimages.com/image/…, /tag/…, its other pages) answer with a permanent redirect
   to the same path on catalog., so search rankings and shared links carry over.
2. The app (homepage, Terms, Privacy, Download, the signed-in app, image links, releases)
   is served at sampleimages.com, with the same pre-render, cookie switch and
   analytics boundary as today.
3. Everything a person sees says SampleImages: the site, emails, legal pages, the Mac and
   Windows apps, installers, the preview image and the walkthrough video.
4. Nothing already out there breaks:
   - image links already pasted (`capture.sampleimages.com/i/…`) keep working for good;
   - installed Mac and Windows apps keep updating from the feed addresses they were built with;
   - installed apps stay signed in and keep their macOS permissions.

## Non-goals

- The API host doesn't move: api.sampleimages.com stays.
- No change to what the product does.
- The public repos (next plan).
- No redesign: the look stays A2; only names, wordmark text and addresses change.

## Anti-goals (fails even if it works)

- A pasted image link or an installed app's update check that starts failing.
- An installed Mac app that loses its sign-in, Screen Recording or Automation permission.
- The catalog losing its search traffic (missing or temporary redirects).
- Analytics running inside the signed-in app (the boundary stays).

## What must not change (stable identifiers)

| Identifier | Why it stays |
|---|---|
| Mac bundle ID `com.meezer.capturesampleimages`, Keychain service, UserDefaults domain | Changing it signs everyone out, drops macOS permissions and breaks Sparkle. |
| Windows Velopack package ID `com.meezer.capturesampleimages` | Velopack updates only within the same ID. |
| Sparkle key, signing identities | Updates must keep verifying. |
| Session cookie name `cap_session`, DB names, server folders | Internal; renaming buys nothing. |
| `capture.sampleimages.com/i/…` and `/download/…` | Already in people's notes and in installed apps. |

## Approaches considered

1. **Same server, root vhost points at the app; capture. kept as an alias (picked).**
   - sampleimages.com's Apache site serves the app's web folder (with the `/i/` rewrite and
     the `/_api` alias that capture. has today).
   - capture.sampleimages.com keeps serving `/i/` and `/download/` from the same folders,
     and permanently redirects everything else to the same path on sampleimages.com.
   - catalog.sampleimages.com gets the catalog's current webroot.
   - Cost: two hosts share one releases folder (by design), and the redirect rules sit in
     the app's `.htaccess`.
2. **Redirect capture. wholesale, including `/i/` and `/download/`.**
   - Simpler rules, but every pasted link and every update check takes a redirect hop.
   - Sparkle and Velopack follow redirects, but a link pasted into Claude over SSH is
     fetched by tools that may not.
   - Rejected: anti-goal 1.
3. **Move the catalog into the app** (one site, catalog pages under a path).
   - One deploy, but two unrelated builds tangled together.
   - Rejected: Pete chose a subdomain.

## The design

**Catalog → catalog.sampleimages.com**
- Cloudflare: a proxied DNS record for `catalog`.
- Server: Apache site for catalog. with the current webroot and its Plausible proxy (`/js2`,
  `/api2`). The shared nginx front needs the new name if it routes by host: **Pete approves
  that edit**.
- Catalog repo: `site` and the Plausible `data-domain` become catalog.sampleimages.com;
  the cron build (`build.bash`) and its rsync target are unchanged.
- Redirects:
  - on sampleimages.com, 301 every catalog path to catalog. (the exact path list is taken
    from the catalog's `dist/` top-level entries, so none is missed);
  - its sitemap moves with it;
  - Plausible: a new site, or the old one renamed (Pete's call, in the plan).

**App → sampleimages.com**
- Server: the root Apache site gets the capture. site's config. The `download/` folder
  stays where it is and both hosts serve it.
- API:
  - `WEB_URL` = https://sampleimages.com, so new image links, email links and the welcome
    email use the root;
  - CORS allows both origins during the move.
- Web:
  - `SITE` in head.ts, canonical links, sitemap, robots and the Plausible domain become
    sampleimages.com;
  - `.htaccess` gains the capture.-host redirect rule (everything but `/i/`, `/download/`
    and `/api/`).
- Signed-in web users sign in once more after the switch: the cookie belongs to
  capture.sampleimages.com. Desktop apps are unaffected (they use api.sampleimages.com).

**Names**
- **Web, emails and legal:**
  - Capture → SampleImages everywhere a person reads it: wordmark, titles, copy, emails,
    `MAIL_FROM` display name, Terms and Privacy ("SampleImages is a service of Meezer,
    LLC"), the preview image;
  - the walkthrough is re-rendered with the new name;
  - the homepage screenshots are reshot once the apps carry the new name.
- **Mac:**
  - display name, menu title, Settings window and dmg name (`SampleImages-<v>.dmg`) change;
  - the bundle's file name (`Capture.app` → `SampleImages.app`) changes only if Sparkle
    replaces a renamed bundle cleanly (checked first in the plan; if not, the file name
    stays and only the displayed name changes);
  - new builds read the appcast at sampleimages.com/download/appcast.xml; old builds keep
    reading the capture. address, which serves the same file.
- **Windows:**
  - a handoff item (API-CHANGES item 4) for the Windows agent: product, tray and installer
    names, and the Velopack feed address moving to sampleimages.com/download/windows/;
  - the package ID stays.

**Order**
1. Catalog to its subdomain, with redirects.
2. App to the root, with capture. redirecting.
3. Names in web, emails and legal.
4. Mac release under the new name.
5. Windows handoff.
6. Video and screenshots.

Each step ships and is checked live before the next.

## Testing

- Web and API tests follow the new names and hosts.
- New tests:
  - the capture.-host redirect rule leaves `/i/` and `/download/` alone;
  - `WEB_URL` drives image links.
- deploy.sh probes:
  - the root serves the homepage;
  - capture. redirects, but serves `/i/` and the feeds;
  - an old catalog address 301s to catalog.;
  - catalog. serves the catalog.
- Mac: an update from the installed 1.0.3 to the renamed build, checked live on Pete's Mac
  (sign-in and permissions kept).

## Open for Pete

1. **The name's spelling:** **SampleImages** (one word, as the catalog's wordmark has it),
   or "Sample Images"?
2. **Linking the two sites:** should the app's footer link to the catalog, and the catalog's
   to the app?
3. **The nginx edit and the Cloudflare DNS record:** both are shared infrastructure, so
   they need your OK.
