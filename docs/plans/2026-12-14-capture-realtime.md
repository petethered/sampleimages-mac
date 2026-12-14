# Capture Realtime Updates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a capture is created, changed or deleted anywhere (a Mac, a browser), every open web app and every Mac signed in to the same account updates within a couple of seconds. A capture taken on one Mac appears in the other Mac's menu.

**Architecture:**
- **Server sends.** The API publishes a tiny event (`{type, publicId}`) to the account's own Ably channel after the response has gone out, using the `server` key.
- **Clients listen.** Clients get a short-lived, subscribe-only token for that one channel from `GET /api/realtime/token`, which the API mints from the `subscribe` key. They listen over Ably's server-sent-events endpoint, then fetch the actual data from our API.
- **No Ably SDKs anywhere.** PHP uses curl, the web app uses `EventSource`, and the Mac uses `URLSession` bytes.

**Tech Stack:** PHP 8.3 (curl), React + TanStack Query (`EventSource`), Swift 6 (`URLSession.bytes`), Ably REST + SSE (API v1.2, host `main.realtime.ably.net`).

**Spec:** Pete's request (2026-12-14), relayed verbatim: "add support for sockets, have web interface automatically update, have app add another client with same login adds an image, etc". The design was approved with "go" after my summary: Ably carries only a change notice, never capture text; there's a channel per account; tokens are subscribe-only for one channel; the Mac shows captures from other Macs; deletes, sharing and revokes propagate; no Ably libraries. Base design: `docs/specs/2026-12-14-capture-design.md` (§2 anti-goals, §6.5 data rules).

## Facts checked live against Pete's keys (2026-12-14)

- **Keys:** `credentials/ably.txt` has `server: <keyName>:<secret>` and `subscribe: <keyName>:<secret>`. Both are in app `XlPiwA`.
- **Clients must be identified,** or every call fails with 40161 "requires an identified client":
  - A token request must include `clientId`.
  - A Basic-auth publish must send the header `X-Ably-ClientId: base64(clientId)`. A `clientId` in the message body is not enough.
- **Token:** `POST https://main.realtime.ably.net/keys/{keyName}/requestToken`.
  - Authenticate with Basic auth using the `subscribe` key.
  - JSON body: `{keyName, clientId, timestamp (ms), ttl (ms), capability: "<JSON string>"}`.
  - The response includes `{token, expires, capability}`.
  - A token whose capability is `{"<channel>":["subscribe"]}` is refused on any other channel with SSE `event: error`, code 40160.
- **Publish:** `POST https://main.realtime.ably.net/channels/{channel}/messages` with Basic auth using the `server` key, the `X-Ably-ClientId` header, and body `{"name": ..., "data": {...}}`. A success returns 201.
- **SSE:** `GET https://main.realtime.ably.net/sse?v=1.2&channels={channel}&accessToken={token}&enveloped=false`.
  - Each message is `id: …`, then `event: message`, then `data: <our JSON data>`. With `enveloped=false` the message `name` isn't delivered, so the event type goes inside `data`.
  - Keepalives are `:keepalive` comment lines.
  - Errors are `event: error` with `data: {"message","code","statusCode"}`. Codes 40140–40149 mean the token has expired or is invalid.
  - `lastEvent={id}` resumes from an event; Ably keeps the connection state for 2 minutes.

## Global Constraints

- **Ably sees only `{type, publicId}`.** No OCR text, notes, tags, app, window titles, URLs, emails or user IDs go into Ably messages, channel names or client IDs (spec §6.5: decrypted text never leaves our server except to the account owner).
- **Event types (exact):** `capture.created`, `capture.updated`, `capture.deleted`, `settings.updated`. `publicId` is present for `capture.*` events and absent for `settings.updated`.
- **Channel:** `capture:` followed by the first 32 hex characters of `hash_hmac('sha256', 'ably-channel|' . $userId, MASTER_KEY)`. **clientId:** `web` or `mac`, followed by `-` and 8 random hex characters per token. The server publishes as `capture-api`.
- **Token:** TTL 3,600,000 ms (1 h); capability `{"<channel>":["subscribe"]}` only. Clients reconnect with a fresh token 60 s before `expires`, or straight away on an error with a code from 40140 to 40149.
- **Reconnecting:** on any other failure, clients wait `min(2^n, 60)` s, starting at 1 s and resetting after a connection that lasted 60 s. After every reconnect they re-fetch, so events missed while disconnected can't leave a stale screen.
- **Publishing never affects an API response:**
  - It runs after the response, through `Mailer::later` (fastcgi_finish_request), with a 3 s curl timeout.
  - A failure is logged as `capture-realtime: publish failed <type> <http status or curl error>`, with no publicId and no user ID.
- **Keys are config constants** in `api/config/baseConfig.php`: `ABLY_SERVER_KEY`, `ABLY_SUBSCRIBE_KEY`, `ABLY_HOST = "main.realtime.ably.net"`. They're committed, by the project's convention (`api/CLAUDE.md`). The web app and Mac never see a key, only tokens.
- **SQL and PHP rules** from `api/CLAUDE.md` and spec §6.8 apply (bound `?`, `\API::error/good200`, swagger updated, `bin/check.sh` clean).
- **Web:** CSP `connect-src 'self' https://main.realtime.ably.net`. No new npm dependencies.
- **Mac:** no third-party packages. Never log the token, publicIds or capture text (`os.Logger` with `privacy: .private`). Remote captures are stored in the app's own store, never in the user's screenshot folder.
- CLI output follows the verbose and SUMMARY rules. Commits have a subject and body, with no AI attribution.

## Review Focus

1. **A Mac's own upload echoes back.** The Mac uploads, then receives `capture.created` for that same capture, possibly *before* its upload response arrives. It must end with exactly one record, the local one. Tested in Task 6 (`ownUploadEchoBeforeResponseMakesOneRecord`).
2. **An expired token, sleep or Wi-Fi loss.** The listener must come back on its own: a fresh token on 4014x, backoff on network errors, and a catch-up fetch after reconnecting. It must never loop quickly or stop for good. Tested in Task 4 (web) and Task 5 (Mac).
3. **Ably is down, or the key is wrong.** Uploads, edits and deletes still succeed with normal timing, and the failure is logged without user data. `/api/realtime/token` answers 503 `realtimeUnavailable`, and clients retry with backoff and show nothing alarming. Tested in Tasks 1–2.
4. **Another account's channel.** A token is only ever issued for the caller's own channel. A signed-out caller gets 401, and an over-eager caller is rate-limited. Tested in Task 1. The 40160 cross-channel refusal is checked live in Task 3.
5. **A storm of events** (bulk deletes, an account with several Macs). The web app collapses bursts into one refetch: invalidations are debounced 300 ms. The Mac handles events one at a time in order, and downloads at most 2 remote images at once. Tested in Tasks 4 and 6.

---

## File structure

```
api/
  config/baseConfig.php            + ABLY_SERVER_KEY, ABLY_SUBSCRIBE_KEY, ABLY_HOST
  src/Realtime.php                 channelFor, requestToken, publish (+ test seams)
  controller/api/realtime/token.php
  routes.php, swagger.yaml, CLAUDE.md
  controller/api/capture/{POST,PATCH,DELETE,revoke}.php, controller/api/settings/PATCH.php   (publish calls)
  tests/Unit/RealtimeTest.php, tests/Integration/RealtimeTest.php
web/
  src/realtime/events.ts           parseEvent, applyEvent (cache effects)
  src/realtime/useRealtime.ts      token fetch, EventSource lifecycle, backoff, refresh
  src/realtime/*.test.ts(x)
  src/layout/AppShell.tsx          mounts useRealtime
  public/.htaccess                 CSP connect-src
mac/Sources/CaptureCore/
  Realtime/SSEParser.swift         line-by-line SSE parser (pure)
  Realtime/RealtimeEvent.swift     the event type
  Realtime/RealtimeClient.swift    token, stream, reconnect, refresh (injectable transport and clock)
  API/APIClient.swift, API/APIModels.swift   realtimeToken, recentCaptures, download; RemoteCapture.context
  Store/CaptureRecord.swift        CaptureSource.remote
  CaptureEngine.swift              apply(_ event:), catchUp(), remote dedupe
mac/Sources/Capture/AppModel.swift, CaptureRow.swift, LatestCard.swift (wire up; "From another Mac" label)
mac/Tests/CaptureCoreTests/{SSEParserTests,RealtimeClientTests,RemoteSyncTests}.swift
```

---

### Task 1: API: channel, tokens and the publisher

**Files:**
- Create: `api/src/Realtime.php`, `api/controller/api/realtime/token.php`, `api/tests/Unit/RealtimeTest.php`, `api/tests/Integration/RealtimeTest.php`.
- Modify: `api/config/baseConfig.php` (the three constants, values from `credentials/ably.txt`), `api/routes.php` (`GET /api/realtime/token`), `api/swagger.yaml`, `api/CLAUDE.md`.

**Interfaces:**
- Produces, on `final class Capture\Realtime`:
  - `public const TYPES = ['capture.created', 'capture.updated', 'capture.deleted', 'settings.updated'];`
  - `public static function channelFor(int $userId): string`, which returns `capture:` plus 32 hex characters.
  - `public static function requestToken(int $userId, string $clientKind): array{token:string, expires:int, channel:string}`. `$clientKind` is `web` or `mac`. `expires` is in ms. It throws `RealtimeUnavailable` on transport failure or a non-2xx answer.
  - `public static function publish(int $userId, string $type, ?string $publicId = null): void`. It validates `$type` against `TYPES` (throws `InvalidArgumentException` otherwise) and queues the send through `Mailer::later`.
  - `public static array $sent = []` (test mode records `{channel, type, publicId}` here instead of sending).
  - `public static ?\Closure $transport = null`, of shape `fn(string $method, string $path, string $basicAuthKey, array $headers, string $jsonBody): array{status:int, body:string}`. When null, a real curl call is made with a 3 s timeout.
- Produces the route `GET /api/realtime/token?client=web|mac`, which needs a cookie session or a Bearer token:
  - Success: 200 `{token, expires, channel, host: "main.realtime.ably.net"}`.
  - Errors: 400 `invalidField` for any other `client`; 401 when signed out; 429 after 60 per user per hour (`RateLimit::hit("realtime-token:{userId}", 60, 3600)`); 503 `realtimeUnavailable` with message `Live updates are unavailable right now.`.

- [ ] **Step 1: Write the failing unit tests** in `tests/Unit/RealtimeTest.php`:
  - `testChannelIsStableAndOpaque`: the same user gives the same channel, two users give different channels, and the channel matches `/^capture:[0-9a-f]{32}$/` and does not contain the user ID.
  - `testRequestTokenSendsSubscribeOnlyCapabilityForOwnChannel`, using a stub `$transport` that records the call:
    - path `/keys/{subscribeKeyName}/requestToken`, with Basic auth using `ABLY_SUBSCRIBE_KEY`
    - body `capability` equal to `json_encode([channelFor(7) => ['subscribe']])` and `ttl` equal to 3600000
    - `clientId` matching `/^web-[0-9a-f]{8}$/`
    - the return value has `channel === channelFor(7)`
  - `testRequestTokenFailureThrows`: the stub returns status 500, and the call throws `RealtimeUnavailable`.
  - `testPublishInTestModeRecordsWithoutUserText`: after `publish(7, 'capture.created', 'AAAAAAAAAAAAAAAA')`, `$sent` equals `[['channel' => channelFor(7), 'type' => 'capture.created', 'publicId' => 'AAAAAAAAAAAAAAAA']]`.
  - `testPublishRejectsUnknownType`
  - `testPublishBuildsTheAblyRequest`: with test mode off and a stub transport, after calling `Mailer::flush()`:
    - path `/channels/{urlencoded channel}/messages`, with Basic auth using `ABLY_SERVER_KEY`
    - the header `X-Ably-ClientId: base64("capture-api")`
    - body `{"name":"capture.created","data":{"type":"capture.created","publicId":"…"}}`
  - `testPublishFailureIsSwallowedAndLogged`: the stub transport throws, `flush()` doesn't throw, and the log line contains neither the publicId nor the user ID (capture it with `ini_set('error_log', tmpfile)`).
- [ ] **Step 2:** Run `vendor/bin/phpunit tests/Unit/RealtimeTest.php`. Expected: FAIL (class missing).
- [ ] **Step 3:** Implement `Realtime.php`:
  - Split each key on its first `:` to get the key name.
  - The real transport is `curl` with `CURLOPT_USERPWD`, `CURLOPT_TIMEOUT => 3`, and `Content-Type: application/json`.
  - Publishing uses `Mailer::later` so it runs after the response.
  - Add the constants to baseConfig.
- [ ] **Step 4:** Run the unit tests. Expected: PASS.
- [ ] **Step 5: Write the failing integration tests** in `tests/Integration/RealtimeTest.php` (they run on the server through `bin/check.sh --remote`):
  - `testTokenNeedsSignIn` → 401.
  - `testTokenForCookieUser`: stub transport, signed-in web user, returns 200 with `channel === channelFor(user)` and `host === 'main.realtime.ably.net'`.
  - `testTokenForBearerDeviceWithClientMac`: the recorded `clientId` starts with `mac-`.
  - `testTokenRejectsUnknownClient` → 400 `invalidField`.
  - `testTokenRateLimited`: the 61st call in an hour → 429.
  - `testTokenWhenAblyDown`: the stub throws → 503 `realtimeUnavailable`.
- [ ] **Step 6:** Implement the controller and route. Update swagger: tag `Realtime`, the operation, the event schema `RealtimeEvent {type, publicId?}`, and how clients connect. In `api/CLAUDE.md`, add a "Realtime" section with the facts above (identified clients, `X-Ably-ClientId`, `enveloped=false`). Run `bin/check.sh` and `bin/check.sh --remote`. Expected: OK, with the new tests passing.
- [ ] **Step 7:** Commit `API: realtime tokens and publisher`.

### Task 2: API: publish on every change

**Files:** Modify `api/controller/api/capture/POST.php`, `PATCH.php`, `DELETE.php`, `revoke.php`, `api/controller/api/settings/PATCH.php`. Test: `api/tests/Integration/RealtimeTest.php` (extend).

**Interfaces:**
- Consumes: `Realtime::publish(int $userId, string $type, ?string $publicId)` and `Realtime::$sent` (Task 1).

| Request | Event | Not sent when |
|---|---|---|
| `POST /api/capture` → 201 | `capture.created` | the answer is 200 `existing: true` (no new capture) |
| `PATCH /api/capture/{id}` → 200 | `capture.updated` | the PATCH body is empty (nothing changed) |
| `POST /api/capture/{id}/revoke` → 200 | `capture.updated` | |
| `DELETE /api/capture/{id}` → 200 | `capture.deleted` | |
| `PATCH /api/settings` → 200 | `settings.updated` (no publicId) | |
| any 4xx | nothing | |

- [ ] **Step 1: Write the failing integration tests**, one per row:
  - `testUploadPublishesCreated`
  - `testDuplicateUploadPublishesNothing`
  - `testPatchPublishesUpdated`
  - `testEmptyPatchPublishesNothing`
  - `testRevokePublishesUpdated`
  - `testDeletePublishesDeleted`
  - `testSettingsPublishesSettingsUpdated`
  - `testFailedRequestsPublishNothing` (a 404 on someone else's capture, a 400 invalidField)
  - `testEventsCarryNoCaptureText`: after an upload with OCR `secret words`, `json_encode(Realtime::$sent)` contains neither `secret` nor the user's email.
- [ ] **Step 2:** Run `bin/check.sh --remote`. Expected: the new tests FAIL.
- [ ] **Step 3:** Add one `Realtime::publish(...)` call to each controller, just before its success response.
- [ ] **Step 4:** Run `bin/check.sh --remote`. Expected: all pass. Commit `API: publish realtime events on changes`.

### Task 3: API: deploy and live check

**Files:** Create `api/bin/realtime-check.php`, a hand-run tool (figlet, colours, and a SUMMARY block).

**Interfaces:**
- Produces: `php bin/realtime-check.php`, run on the server. It:
  1. requests a token for the test account (by email `test@example.com`, looked up in the DB)
  2. opens SSE with curl for 10 s
  3. calls `Realtime::publish($testUserId, 'settings.updated')` and flushes
  4. checks the event arrives
  5. checks that the same token on another account's channel gets `event: error` code 40160

  It prints `realtime-check: OK` or FAILED lines.

- [ ] **Step 1:** Write the script, then run `bin/deploy.sh`.
- [ ] **Step 2:** On the server, run `php bin/realtime-check.php`. Expected: `realtime-check: OK`, with `event received`, `other channel refused (40160)` and the publish timing under 300 ms after the response.
- [ ] **Step 3:** Run `curl https://capture.sampleimages.com/api/realtime/token?client=web` with no cookie. Expected: 401. Commit `API: realtime live check tool`.

### Task 4: Web: live updates

**Files:**
- Create: `web/src/realtime/events.ts`, `web/src/realtime/useRealtime.ts`, `web/src/realtime/events.test.ts`, `web/src/realtime/useRealtime.test.tsx`.
- Modify: `web/src/api/endpoints.ts` (`getRealtimeToken`), `web/src/api/types.ts` (`RealtimeToken`, `RealtimeEvent`), `web/src/layout/AppShell.tsx`, `web/public/.htaccess` (CSP), `web/CLAUDE.md`.

**Interfaces:**
- Consumes: `keys`, `putCapture`, `dropCapture`, `getCapture` (Plan 3).
- Produces:
  - `type RealtimeEvent = {type: 'capture.created'|'capture.updated'|'capture.deleted'|'settings.updated'; publicId?: string}`
  - `parseEvent(data: string): RealtimeEvent | null`, which returns null for bad JSON, an unknown type, or a `capture.*` event without a 16-character base62 publicId.
  - `applyEvents(qc: QueryClient, events: RealtimeEvent[]): void`:
    - `capture.deleted` → `dropCapture`
    - `capture.updated` → invalidate `keys.capture(id)` and `keys.allCaptures`
    - `capture.created` → invalidate `keys.allCaptures`
    - `settings.updated` → invalidate `keys.settings` and `keys.me`
    - a batch invalidates each key once
  - `useRealtime(): {status: 'connecting'|'live'|'offline'}`, mounted once in `AppShell` for signed-in pages.
  - `getRealtimeToken() → {token, expires, channel, host}` (`GET /api/realtime/token?client=web`).

**Behaviour of `useRealtime`:**
- It opens `new EventSource(`https://${host}/sse?v=1.2&channels=${encodeURIComponent(channel)}&accessToken=${encodeURIComponent(token)}&enveloped=false`)`.
- Messages are buffered and passed to `applyEvents` 300 ms after the last one.
- **Ably errors:** on `error` events whose data has a code from 40140 to 40149 → close, fetch a new token, reopen.
- **Other failures:** a native `onerror` (EventSource auto-retries with the same token, which breaks once it expires) → close, and reopen with a new token after backoff `min(2^n, 60)` s.
- Refresh timer: reopen with a new token at `expires − 60 s`.
- After every (re)open except the first, invalidate `keys.allCaptures` (catch-up).
- It closes everything on unmount (sign-out).
- When the token endpoint fails, it backs off like any other failure, and shows no banner or error in the UI.

- [ ] **Step 1: Write the failing tests:**
  - In `events.test.ts`:
    - `parses each event type`
    - `rejects bad JSON, unknown types and bad ids`
    - `deleted drops the capture from lists and detail`
    - `updated invalidates that capture and the lists`
    - `created invalidates the lists`
    - `settings invalidates settings and me`
    - `a burst invalidates each key once` (a spy on `qc.invalidateQueries`)
  - In `useRealtime.test.tsx`, with a `FakeEventSource` installed on `globalThis` (it records URLs, and lets the test emit `message`, Ably `error` and native error) and fake timers:
    - `opens the Ably SSE url with the token`
    - `a message updates the grid after 300 ms`
    - `token error 40142 reconnects with a new token immediately`
    - `network errors back off 1, 2, 4 s and reset after a minute live`
    - `refreshes the token 60 s before it expires`
    - `catches up after a reconnect` (lists invalidated)
    - `token endpoint 503 retries with backoff and shows nothing`
    - `unmount closes the stream and clears timers`
- [ ] **Step 2:** Run `npx vitest run src/realtime`. Expected: FAIL.
- [ ] **Step 3:** Implement. Mount the hook in `AppShell`. Add `https://main.realtime.ably.net` to the CSP `connect-src`. In `web/CLAUDE.md`, add a line on live updates.
- [ ] **Step 4:** Run `bin/check.sh`. Expected: OK. Commit `Web: live updates over Ably`.

### Task 5: Mac: SSE parser and realtime client

**Files:**
- Create: `mac/Sources/CaptureCore/Realtime/SSEParser.swift`, `Realtime/RealtimeEvent.swift`, `Realtime/RealtimeClient.swift`.
- Modify: `API/APIClient.swift` and `API/APIModels.swift` (`realtimeToken()`).
- Tests: `mac/Tests/CaptureCoreTests/SSEParserTests.swift`, `RealtimeClientTests.swift`.

**Interfaces:**
- `public struct SSEMessage: Equatable, Sendable { public var id: String?; public var event: String; public var data: String }`.
- `public struct SSEParser { public mutating func feed(line: String) -> SSEMessage? }`:
  - It handles `id:`, `event:` (default `message`) and multi-line `data:`.
  - A blank line ends a message.
  - `:` comment lines are ignored.
  - A message with no data emits nothing.
- `public struct RealtimeEvent: Equatable, Sendable { public enum Kind: String, Sendable { case created = "capture.created", updated = "capture.updated", deleted = "capture.deleted", settings = "settings.updated" }; public var kind: Kind; public var publicId: String? ; public static func parse(_ data: String) -> RealtimeEvent? }`. The validation is the same as on the web.
- `public struct RealtimeToken: Decodable, Sendable { token: String; expires: Int /* ms */; channel: String; host: String }`. The protocol gets `func realtimeToken() async throws -> RealtimeToken` (`GET /api/realtime/token?client=mac`, Bearer).
- `public protocol SSETransport: Sendable { func lines(_ url: URL) async throws -> AsyncThrowingStream<String, Error> }`. The real implementation uses `URLSession.bytes(from:).lines`, with `timeoutIntervalForRequest` 90 s (keepalives arrive well inside that).
- `public actor RealtimeClient`:
  - `init(api: CaptureAPI, transport: SSETransport, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }, now: @escaping @Sendable () -> Date = { Date() })`
  - `func run(onEvent: @escaping @Sendable (RealtimeEvent) async -> Void, onConnect: @escaping @Sendable (_ isReconnect: Bool) async -> Void) async`: loops until cancelled.
  - `func stop()`
  - Its rules match the web's:
    - a fresh token on 4014x
    - `min(2^n, 60)` s backoff on other errors, reset after 60 s live
    - reconnect at `expires − 60 s`
    - `lastEvent` passed when reconnecting within 2 minutes
  - On `APIError.unauthorized` it stops and does nothing more. AppModel restarts it on sign-in.

- [ ] **Step 1: Write the failing tests:**
  - `SSEParserTests`:
    - `parsesMessageWithId`
    - `ignoresKeepaliveComments`
    - `joinsMultiLineData`
    - `errorEventKeepsName`
    - `blankLineWithoutDataEmitsNothing`
  - `RealtimeClientTests`, with a fake API, a scripted transport and a recorded `sleep`:
    - `deliversParsedEvents`
    - `tokenErrorFetchesNewTokenWithoutBackoff`
    - `networkErrorsBackOff1_2_4ThenCapAt60`
    - `backoffResetsAfterAMinuteLive`
    - `reconnectsBeforeTokenExpiry`
    - `passesLastEventWhenResumingQuickly`
    - `unauthorizedStopsTheClient`
    - `onConnectSaysWhetherItIsAReconnect`
- [ ] **Step 2:** Run `mac/bin/check.sh`. Expected: the new tests FAIL to compile or fail.
- [ ] **Step 3:** Implement. Lines go through the parser. An `error` message's data is decoded as `{code:Int}` to tell token errors apart.
- [ ] **Step 4:** Run `mac/bin/check.sh`. Expected: all pass, no warnings. Commit `Mac: realtime client over Ably SSE`.

### Task 6: Mac: remote captures in the menu

**Files:**
- Modify: `CaptureCore/Store/CaptureRecord.swift` (`CaptureSource.remote`), `API/APIModels.swift` (`RemoteCapture.context: RemoteContext?`), `API/APIClient.swift` (`recentCaptures`, `download`), `CaptureEngine.swift`.
- Test: `mac/Tests/CaptureCoreTests/RemoteSyncTests.swift`.

**Interfaces:**
- Consumes: `RealtimeEvent` (Task 5), `LocalStore.add/update/records`, `ImageNormalizer.pixelHash/cgImage/thumbnail`.
- Produces:
  - `RemoteContext: Codable { app, window, url: String?; ocr: String; tags: [String] }`. It's decoded when present; old records stay valid (optional).
  - `CaptureAPI` gains:
    - `func recentCaptures(limit: Int) async throws -> [RemoteCapture]` (`GET /api/captures?limit=`)
    - `func download(_ url: URL) async throws -> Data` (Bearer not sent: the links are signed)
  - `CaptureEngine` gains:
    - `public func apply(_ event: RealtimeEvent) async`
    - `public func catchUp() async`, which fetches the 20 newest and adds any this Mac doesn't have (by publicId) that are newer than its oldest kept record.
  - `LocalStore.remove(_ id: UUID) throws` deletes the record and its two files.

**Rules:**
- **`created`:**
  - Ignore it if any record's `remote?.publicId` matches.
  - Otherwise wait 3 s (this Mac's own upload response usually lands first), then check again.
  - Then fetch the capture and download `privateUrl`, at most 2 downloads at once.
  - If a local record has the same `pixelHash`, it's this Mac's capture: attach the remote data to that record, and add nothing.
  - Otherwise add a record with `source: .remote`, `status: .uploaded`, `meta` built from `context`, and a thumbnail made locally with `ImageNormalizer.thumbnail`.
- **Upload success** (existing path in `recordDidChange`): if a `.remote` record has the same publicId, remove it.
- **`updated`:** refresh `remote` (links, shared) through `GET /api/capture/{id}`, for any record with that publicId.
- **`deleted`:** remove the record and its files from the app's store. The user's screenshot folder is never touched.
- **`settings`:** ignore.
- A 404 while fetching: ignore (it was deleted meanwhile).
- The UI: `CaptureRecord.sourceLine` appends ` · other Mac` for `.remote`.

- [ ] **Step 1: Write the failing tests** in `RemoteSyncTests`, using fakes for the API and store:
  - `createdFromAnotherMacAddsRecordWithImageAndThumb`
  - `createdForKnownPublicIdDoesNothing`
  - `ownUploadEchoBeforeResponseMakesOneRecord`: the event arrives while the local record is `.uploading`. The fake upload returns the same publicId and the pixels match. The result is 1 record, `source` not `.remote`.
  - `uploadSuccessRemovesDuplicateRemoteRecord`
  - `updatedRefreshesLinksAndShared`
  - `deletedRemovesRecordAndFiles`: the files are gone, and nothing outside the store root is touched.
  - `deletedUnknownIsIgnored`
  - `notFoundWhileFetchingIsIgnored`
  - `catchUpAddsOnlyMissingNewerCaptures`
  - `atMostTwoDownloadsAtOnce`: 5 created events, and the fake download records peak concurrency ≤ 2.
  - `remoteContextFeedsAIPasteAndSearch`: a remote record's AI paste block has the app, window and OCR from `context`.
- [ ] **Step 2:** Run `mac/bin/check.sh`. Expected: the new tests fail.
- [ ] **Step 3:** Implement in `CaptureEngine` (the event handling is serial: events go through an `AsyncStream` consumed by one task) and `LocalStore.remove`.
- [ ] **Step 4:** Run `mac/bin/check.sh`. Expected: all pass. Commit `Mac: captures from other Macs and the web stay in sync`.

### Task 7: Mac: wire up, install and live test

**Files:** Modify `mac/Sources/Capture/AppModel.swift`, `mac/CLAUDE.md`.

**Interfaces:**
- Consumes: `RealtimeClient.run(onEvent:onConnect:)`, `CaptureEngine.apply`, `CaptureEngine.catchUp`.
- Behaviour: start the client when signed in (on launch with a token, and after sign-in). Stop it on sign-out or 401. `onConnect` calls `engine.catchUp()`. Wake from sleep needs no special code: the stream fails, and backoff reconnects.

- [ ] **Step 1:** Wire up. Run `mac/bin/check.sh`, then `mac/bin/build.sh --install`. Expected: OK, installed.
- [ ] **Step 2: Live test with test@example.com**: the Mac app is signed in, and the web app is open in Pete's Chrome (Browser 2). Each item is recorded as ok or failed.
  1. Upload a capture from the web page (as in the Plan 3 live check). Within 3 s, the Mac menu shows it with "· other Mac", and clicking its thumbnail copies the image.
  2. Take a ⌘⇧4 screenshot. Within 3 s, the web grid shows it without a reload. The Mac menu shows it once, with no duplicate.
  3. Share it on the web. The Mac's Copy share URL works without a share call. Then unshare it.
  4. Delete the web-uploaded capture on the web. It leaves the Mac menu.
  5. Turn Wi-Fi off for 30 s, upload from the web, and turn Wi-Fi back on. Within 60 s the Mac shows the new capture (catch-up).
  6. Delete every test capture made here (on the web), and confirm the Mac menu is clean.
  - Don't touch Pete's other captures.
- [ ] **Step 3:** Update `mac/CLAUDE.md` (realtime notes). Commit `Mac: live updates wired up`.

### Task 8: Docs, progress page and final review

**Files:** Modify root `CLAUDE.md`, `docs/progress/index.html` (via `set-status.py`), `docs/progress/embed-docs.py` (this plan as a tab).

- [ ] **Step 1:** In the root `CLAUDE.md`, add a "Realtime" line: Ably, keys in baseConfig and `credentials/ably.txt`, the live check tool, and the identified-client rule.
- [ ] **Step 2: Final review:** one pass over the whole diff.
  - Run these agents in parallel, in one message, REPORT ONLY: architecture-review, design-consistency, code-organization-naming, `php-code-reviewer` and `php-static-analysis` (PHP changed).
  - Give them this plan's Review Focus verbatim.
  - Verify each finding against the code. Fix Critical and Important findings, each with a test that fails first. Ledger the minors.
- [ ] **Step 3:** Run `api/bin/check.sh --remote`, `web/bin/check.sh` and `mac/bin/check.sh`, then deploy the API and web. Commit `Complete realtime updates`, push, and publish the progress page.
