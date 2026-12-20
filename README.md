**English** · [Français](README.fr.md)

# Hermes iOS

Native iPhone client (SwiftUI) for Nous Research's [Hermes Agent](https://github.com/NousResearch/hermes-agent).
The task runs on your Mac, not in the app: you start a request from the iPhone, put it down, and come back to read the
result. Prerequisites: a Mac running Hermes (API server), and either Tailscale or iroh pairing
(plugin `server/plugin/pocket-link`) to reach that Mac from the iPhone. Independent project, not affiliated with Nous Research.

The app UI, code comments and detailed design docs (ADRs, server READMEs) are in French.

The `com.attilakrb.*` identifiers (bundle id, App Group, background task) are the author's: replace the prefix with
your own and pick your Team in Xcode before building for your device.

- iOS 27+, iPhone and iPad, no external dependencies
- API key stored in the Keychain
- Streaming chat, stop button, new conversation, copy replies
- Collapsible tool progress under each reply
- Projects: group tasks, with an optional Mac folder where the agent works
- Background: execution continues on the Mac if the app is suspended or killed

### Background (invariants)

- The task runs on the Mac (`/v1/runs`), never in the app. The message keeps `runID` and
  `lastSeq` (saved on each tool call, when going to the background and on close).
- On return (foreground, relaunch, opening the task), the app resumes the stream with
  `Last-Event-ID: lastSeq`; if the stream has expired (404), it reads `GET /v1/runs/{id}` (`output`).
- An in-progress message WITH a `runID` is never marked "interrupted" on load.
- In the background: a few tens of seconds of tracking (`beginBackgroundTask`), then
  iOS refresh (`BGAppRefreshTask` `com.attilakrb.hermesclient.runs`) and a local notification.
- Stop = `POST /v1/runs/{id}/stop`. `Idempotency-Key` = message id: no double execution.

### Sync with the Mac's conversations (invariants)

- List: `GET /api/sessions` in pages of 200 (cap 2000) when the app and the list open (at least 10 s between
  two calls), on pull-to-refresh, on return to the foreground and on iOS refresh.
  The Mac is authoritative for its sessions (title, activity); archived/hidden ones are ignored.
- Never a duplicate: a Mac session already represented by an app conversation
  (`sessionID`, or the `runID` of one of its messages) is not imported. While a request
  is waiting for its `run_id`, nothing is imported (its session is already listed by the Mac).
- Deleting in the app deletes nothing on the Mac: the sessions are excluded from later
  syncs (`hermes.hiddenSessions`, UserDefaults).
- Thread: `GET /api/sessions/{id}/messages?order=latest&limit=500`, loaded on open if
  `message_count` changed, never during a reply. Tool results, `hidden`/`process_complete`
  messages and gateway notifications (footer `[INTERNAL NOTIFICATION`) are hidden.
  Requests sent through `/v1/runs` arrive marked `internal_notification` (Hermes), so
  only the footer is used for hiding, not `display_kind`.
- Sending: `POST /v1/runs` with `session_id` and without `conversation_history` (the Mac reloads
  the session history). A new app conversation takes the run of its first request as its session.
  Conversations that predate the sync (no `sessionID`) still send their full history.

### Projects

Local to the app (`conversations.projects.json`), since the Hermes API does not expose the Mac's projects.
The folder is sent as `cwd` in `POST /v1/runs`: the Mac records it on the session (the desktop then
files it under the project whose folder contains that path) and the agent works there. Invariants:
- `cwd` is only sent for a task in a project with a folder; otherwise the field is absent.
- A 400 `invalid_cwd` (folder missing on the Mac) retries the same request without `cwd`, same
  `Idempotency-Key`: the task still starts, filed under "Accueil" (Home).
- The `instructions` directive ("work in this folder") is still sent: a Hermes without the
  `cwd` field ignores the field and the agent still follows the folder.
- On the Mac side, the gateway must accept the `cwd` field of `POST /v1/runs`; otherwise it is ignored (fallback above).
  If your Hermes does not handle it, a local gateway patch is needed (not provided here).
Dev pre-import: `DEVICECTL_CHILD_HERMES_PROJECTS='[{"name":"…","path":"/Users/…"}]'`
(JSON list of `{name, path}`, to be built from your own projects).

### iroh transport (invariants)

- A `hermes-iroh://<64 hex>` address routes all requests through iroh (`IrohURLProtocol`, installed in
  the single `URLSession` of `HermesAPIClient.makeSession()`). HTTPS is unchanged.
- Wire contract: one QUIC stream = one raw HTTP/1.1 request, `Connection: close`,
  ALPN `hermes-api/1`. Do not add any byte or header on the bridge side.
- A request is never replayed once any of its bytes have been sent; only opening the stream is retried, once.
- The device key (Keychain, after first unlock) must never be replaced by an ephemeral key:
  its identifier is what the Mac authorizes (`hermes pocket-link allow <id>`, shown in settings).
- Mac side: plugin `server/plugin/pocket-link/` (see its README). Tests: `server/plugin/.venv/bin/pytest`.
- App E2E: `TEST_RUNNER_HERMES_IROH_E2E_ID=<bridge id> xcodebuild test -only-testing:HermesClientTests/IrohE2ETests`.
- One iroh connection per (Mac, ALPN) pair. The URL port selects the ALPN: none = API (`hermes-api/1`), 8443 = management
  (`hermes-mgmt/1`), any other port = error. The entered or paired address never carries a port.
- Pairing: `hermes pocket-link pair` on the Mac (QR + `hermes://pair?...` link), scanned or pasted into the app. The code
  is single-use; the app stores the address, API key and management token as soon as the response arrives, then verifies via `/health`.
- Management over iroh: the bridge adds `X-Hermes-Peer`, mobile-gw requires it on its iroh listener (`iroh_listen_port`) but this
  header does not authenticate: only the `hmc_<8 hex>_<43 chars>` token does. The listener type comes from the server, never from a header.
- Pairing E2E: `TEST_RUNNER_HERMES_IROH_E2E_PAIR_LINK=<link>` and `TEST_RUNNER_HERMES_IROH_E2E_MGMT_ID=<id>`
  (`-only-testing:HermesClientTests/IrohPairE2ETests`).

### Bots

A Bot is a Hermes profile on the Mac (`~/.hermes/profiles/<profile>`), served by the same gateway under
`/p/<profile>/…` (`multiplex_profiles: true`). The API does not list profiles: you add them in
`Réglages > Bots` (Settings > Bots) (name, profile, key). Invariants:
- Each Bot has its own key (`API_SERVER_KEY` in `~/.hermes/profiles/<profile>/.env`, hot-reloaded
  by the gateway); the Mac rejects the main profile's key under `/p/<profile>/`. Keys are in the Keychain,
  account `hermes.apiKey.<profile>`; the Bot is only saved after a successful `GET /api/sessions`.
- A conversation keeps its Bot (`Conversation.profile`, nil = main): requests, tracking,
  stop, approvals and thread always go to it, whatever the current filter.
- A session number is only unique within a Bot: merging and hiding after deletion
  are done per Bot (hiding key `<profile>/<session>`, unchanged for the main profile).
- A Bot's "Bot Chat" is `hidden` from the desktop list: it is read separately
  (`/api/sessions?title=Bot Chat&include_hidden=true`) and pinned at the top. Replying to it = `/v1/runs`
  with its `session_id`, like any Mac conversation.
- The list filter (Tous / Principal / a Bot — All / Main / a Bot) also picks the Bot for a new task;
  it can be changed in the task sheet until the task has started. Projects and `cwd`: main profile only.
- Empty Mac sessions (`message_count` 0, a tab opened then left): never imported.
- Removing a Bot deletes nothing on the Mac and does not hide its sessions.

### iPad, widgets, Keychain (Batch 4)

- iPad: in "regular" width (full screen, wide split view) the task list is a permanent column
  (`NavigationSplitView`); in compact width (iPhone, narrow split view) it stays a sheet.
- "Taches Hermes" (Hermes Tasks) widget (`HermesWidgets`, App Group `group.com.attilakrb.hermesclient`): the app writes a
  snapshot (running count + the 4 latest titles truncated to 60 chars, never a reply or a key) on each
  save of the real history; titles are `privacySensitive`. The widget makes no network calls.
- Skills: read-only list (`/api/skills`) already in Management. Cron: NOT exposed by the proxy in v1
  (ADR-0001, excluded for all methods): no screen until an allowlisted route exists.
- Keychain (`KeychainMigration`, versioned by `hermes.keychainVersion`): API keys (main + Bots)
  `AfterFirstUnlockThisDeviceOnly` (background invariant: never tighten); `hmc_` token
  `WhenUnlockedThisDeviceOnly` (tokens saved earlier are rewritten at launch). `write` scope
  (v2): `BiometricKeychain` (`.biometryCurrentSet`, `WhenPasscodeSetThisDeviceOnly`), reading = Face ID prompt;
  not wired up while the proxy rejects `write`.
- INVARIANT: Keychain migration is non-destructive and never runs outside protected data. `KeychainStore.save` =
  `SecItemUpdate` (otherwise `SecItemAdd`), never a delete before a successful write; the migration only runs if
  `UIApplication.isProtectedDataAvailable`, otherwise deferred to `protectedDataDidBecomeAvailable`; a failure leaves
  the value readable and the version unwritten; no class is downgraded (only an over-strict API key
  is brought down to the `AfterFirstUnlockThisDeviceOnly` floor).
- INVARIANT address: `ServerAddressValidator.validate` (pure) rejects port, path (including a trailing `/`), http, literal IP, IPv6, short name, `user@`, query, fragment, non-ASCII; localhost/127.0.0.1 only in DEBUG. A rejected address issues no request; messages are fixed, never the input. An already-saved value that is rejected is not tested, and a message is shown in `Réglages` (Settings).
- INVARIANT token: `contracts/hmc-token.regex` (body without anchors) + `hmc-token.cases.json` (dummy values) shared between `ManagementTokenFormat` (Swift) and the proxy's `TOKEN_RX` (`\A…\Z`), cross-checked by the tests on both sides. `Jeton` (Token) field: whitespace/newlines stripped, invalid format = no Keychain write, never echoed.
- Keychain migration log: os_log notice `.public`, versions, result, fixed category + old/new classes; never the value, account or service.
- Keychain tests: require a signed build (do not pass `CODE_SIGNING_ALLOWED=NO`).

## 1. Set up Hermes on the Mac

In `~/.hermes/.env`:

```env
API_SERVER_ENABLED=true
API_SERVER_PORT=8642
API_SERVER_HOST=127.0.0.1
# + the API key variable given in the Hermes docs (API Server section)
```

Then start the gateway:

```bash
hermes gateway
```

Check locally:

```bash
curl -H "Authorization: Bearer <cle>" http://127.0.0.1:8642/v1/models
```

## 2. Make Hermes reachable from the iPhone (pairing, no Tailscale)

No open port, no account: the Mac and the iPhone reach each other through iroh, from anywhere (ADR-0002).

1. Install the bridge in Hermes, then restart the gateway:

   ```bash
   hermes plugins install ATTILA-KRB/hermes-ios/server/plugin/pocket-link --yes-deps --enable
   hermes pocket-link status   # "Pont : demarre", "API : cle presente" (Bridge: started, API: key present)
   ```

2. Show the pairing QR code (valid for 5 minutes, single use):

   ```bash
   hermes pocket-link pair
   ```

3. In the app: `Scanner le QR code du Mac` (Scan the Mac's QR code) or `Coller le lien d'appairage` (Paste the pairing link). The app saves the address and the key.

Remove a device: `hermes pocket-link list` then `hermes pocket-link revoke <start of the identifier>`.
Bridge update: same install command with `--force`, then restart the gateway.
Management (kanban, skills, Bots) over this path: `"iroh_listen_port": 9122` in `~/.hermes/mobile-gw/config.json`
(see `server/mobile-gw/README.md`), then pair again to receive the token.

## 2 bis. Alternative: HTTPS address via Tailscale

Hermes stays on `127.0.0.1`; Tailscale provides a private HTTPS URL with a real certificate.

1. Install Tailscale on the Mac and the iPhone, same account.
2. Enable HTTPS in the Tailscale console (DNS > HTTPS Certificates) if not already done.
3. On the Mac:

   ```bash
   tailscale serve --bg 8642
   tailscale serve status   # shows the URL, e.g. https://mon-mac.tailnet.ts.net
   ```

4. Prevent the Mac from sleeping on AC power (System Settings > Battery / Energy Saver).

No HTTP or IP-address alternative: the app rejects any address that is not a fully qualified
domain name over `https` (see "Address and key"). In Debug builds only, a
local address is tolerated for the simulator.

## 3. Generate and run the Xcode project

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
xcodegen generate
open HermesClient.xcodeproj
```

In Xcode:

1. Target `HermesClient` > Signing & Capabilities: pick your Team (Apple Developer account).
   If the bundle id is already taken, change `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml`.
2. Connect the iPhone by USB, choose it as the destination, then Run (Cmd+R).
3. On the iPhone, the first time: Settings > Privacy & Security > Developer Mode, enable it and restart.
4. In the app: `Réglages` (Settings) > paste the Tailscale URL and the key > `Tester la connexion` (Test connection).

Unit tests: Cmd+U in Xcode, or

```bash
xcodebuild test -project HermesClient.xcodeproj -scheme HermesClient \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Structure

```
HermesClient/
  App/            SwiftUI entry point
  Models/         messages and tool steps
  Networking/     HTTP client, SSE parser, Hermes event decoding
  Storage/        Keychain, settings, conversations, sync with the Mac
  ViewModels/     chat logic
  Views/          SwiftUI screens
HermesClientTests/  tests for the SSE parser, decoding and the client
```

## Known limitations

- An unknown stream event is ignored, without crashing.
- Only the 2000 most recent Mac sessions are synced, and the last 500
  messages of a session.
- A conversation created in the app before the sync sends its history with every message.
- The Mac keeps a run's stream for only a few minutes and its status until the
  gateway restarts: after that, the reply is marked "resultat introuvable" (result not found).

## Management access (proxy :8443, ADR-0001)

- Read-only in v1: profiles, skills, kanban, via the `hermes-mobile-gw` proxy published by `tailscale serve --https=8443` (same host as the gateway, no path prefix, never funnel; ADR-0001 rev. 2).
- `hmc_…` token dedicated to the app, in the Keychain (`hermes.mgmtToken`, `WhenUnlockedThisDeviceOnly`; the API key stays `AfterFirstUnlock` for the background), never in UserDefaults or in logs/URLs. Distinct from the gateway's API key.
- Runs, sessions and the background stay on the gateway (`/v1/runs`): no second run pipeline.
- 401 = token revoked: clear the Keychain and prompt to pair again. The `hmc_` token never goes to the gateway :8642, the API key never to :8443.
- 404/403 = feature hidden (`ManagementError.unavailable`), not an error. Tolerant decoding (unknown fields ignored).
- Bots: `GET /api/profiles` (+ `/active`, `/sessions/sidebar`). There is no `GET /api/profiles/{name}` on the Hermes side: a Bot's detail is an item of the list (`HermesManagementClient.profile(named:)`). 429 = `Retry-After` exposed by `ManagementError.rateLimited`.

### Attachments (`/v1/runs`)

- Images: `image_url` parts as `data:image/jpeg;base64,…` in `input` (multi-part user message), downscaled to 2048 px and 4 MB before sending (`AttachmentPreparer`). Without an image, `input` stays a string (body unchanged).
- UTF-8 text files (48 KB max): inserted into the message text between named delimiters; any other type is rejected with the reason. The Mac silently truncates at 65,536 characters: the app refuses to send beyond that. Nothing goes through the proxy (GET only, 10 routes). Future path for PDF/Office: native `file_id` (`/v1/files`).
- Only metadata (name, type, size) is kept in the conversation; the bytes are never saved. The background invariants are unchanged: the file upload precedes `POST /v1/runs`, and the run itself is still tracked by `RunMonitor`.

### Batch 3: kanban, search, export, tools (invariants)
- Kanban card: `GET :8443/api/plugins/kanban/tasks/{id}` only, id validated `^t_[0-9a-f]{8}$` on the client; comments sorted by date; 404 = card unavailable, no alert.
- :8642 has no full-text search (`title=` = exact match): session search filters on the client (`RemoteSession.matches`, 200 most recent).
- Export: Markdown composed locally from the loaded thread (no export route), temporary file, QuickLook preview; the code fence gets longer if the content already contains ```.
- Tool cards: arguments/result read from `/api/sessions/{id}/messages` (linked by `tool_call_id`), capped at 4000 characters; live tracking only gives a summary. Optional fields: older saves remain decodable.

## Navigation: rail, drawer and scene

`RootView` is the shell, modeled on the desktop app: a rail of destinations (Chat, Agents, Salles (Rooms), Routines,
Capacites (Capabilities), Kanban, Mac; Réglages (Settings) at the bottom), the conversations panel, then the scene. On iPhone the left
side is a drawer; on a wide iPad it is anchored. The visual language is described in `DESIGN.md`
(tokens: `Views/Theme.swift`, primitives: `Views/DesignSystem.swift`). Invariants:

- The conversation stays mounted while a page is shown (opacity 0, non-interactive): going back loses neither the draft nor the position.
- Swiping from the left edge opens the drawer only on the conversation; in a pushed page it remains iOS's back gesture.
- Pages that read the Mac (Routines, Capacites, Mac) share the Bot stored under `nav.more.profile`.
- A thread shorter than the screen is never scrolled "to the bottom" (`contentOverflows` in `ChatView`): otherwise it detaches from the strip and leaves a gap above the first message.
- A finished series of more than 4 tools is shown collapsed (`ToolTable.collapseThreshold`); while running everything stays visible.
- No literal color or font outside `Theme.swift` (exception: the widget, which cannot access the app target).
- Embedded fonts: Oswald and Mona Sans (OFL, licenses in `HermesClient/Fonts`), declared via `UIAppFonts` in `project.yml`.
- Simulator screenshots (Debug build only): `-shell.menu YES` opens the drawer, `-shell.destination <place>` opens a page, `-shell.open N` reopens the Nth conversation. After `xcodebuild test`, restart the simulator: the tests leave the notifications alert in the foreground.

- The conversation thread is unique: `ChatViewModel` belongs to `RootView` and is shared; opening a Bot from Bots reopens its Bot Chat (or its most recent conversation) in Conversations.
- Unread state is purely local (`ReadMarkers`, UserDefaults, never sent to the Mac). A missing marker is initialized to the current state (`seed`): existing history is never counted as unread. A user message or a reply still streaming does not count.
- Rooms: `/api/groups` is still served by :8642 (a route served by the gateway), never by the :8443 proxy. A 404 = empty list.
- Group creation (`Nouveau groupe` (New group) sheet, button in Conversations and Rooms): `POST :8642/api/groups` with the API key, never :8443 nor `hmc_`. Body `{client_request_id, name, members:[{profile, handle}]}`, without `room_id`; participants sorted/deduplicated, 2 to 6 Bots, private profiles (Settings) and `default` excluded from the choices, name trimmed (200 max, Cc/Cf characters removed). `client_request_id` is generated once per sheet opening, reused for an identical retry (200 `idempotent`: existing room opened, never duplicated) and regenerated if the name or participants change or after a 409 (a 400 "same key, different body" from the current server gives the fixed 400 message). 400/403/409/429/network errors: fixed messages, without echoing the input. The starting topic is sent via `sendGroupMessage` after creation; on failure the room opens with a banner and `Renvoyer` (Resend), which never calls `createGroup`. Tests: `GroupCreateTests` (fake URLProtocol, route not deployed).
- Agents page: the gateway status comes from the management proxy (:8443) and is only shown if the management token is set.
- Markdown: besides headings, lists and code, `>` quotes, rules, task lists and tables (alignments `:--`/`:-:`/`--:`, horizontal scrolling). A block left unclosed while streaming is rendered as is.

## New group: members without a key (invariant)

- A room member is just a profile name: only the host (gateway) uses an API key. Never make choosing a member conditional on a Bot being "tested and saved".
- Candidates = the app's Bots + `GET /api/profiles` (:8443 proxy, if an `hmc_` token is set); profiles in the `Profils privés` (Private profiles) list (`Réglages → Groupes → Profils privés`, i.e. Settings → Groups → Private profiles; empty by default) and `default` are always excluded; the server also rejects those profiles.
- Fallback when the proxy is unreachable: free entry of a valid name (`Bot.normalizedProfile`), added and checked.

## Conversation list: pagination (invariant)

- `listSessions` follows `has_more` with `offset` (pages of 200, server cap) up to 2000 conversations; a single page is not enough (the root profile has > 1000). A `limit` < 200 stays a single page (connection test).
- Other Bots without a key (profil-a, profil-b…) are only readable via the :8443 proxy's `GET /api/profiles/sessions/sidebar`; private profiles stay excluded.

## Desktop parity (2026-12): invariants

### Address and key
- The `Adresse` (Address) field in settings is local input: the address and key are only written after
  a successful test (`AppSettings.testAndSave`). A partial keystroke never goes out on the network.
- `AppSettings.configuration` runs the saved address through `ServerAddressValidator` on every
  send: a rejected address (http, IP, port, path) is never used, even if inherited.

### History
- History is never overwritten by a failed read: unreadable file = no write until
  a read has succeeded; corrupted or truncated file = copy `*.corrupt-<timestamp>.json`
  first (3 copies kept); each conversation is decoded separately.
- An `upsert` with no content change modifies neither `updatedAt` nor the order.
- JSON written off the main thread (serial, coalesced, atomic queue,
  `completeFileProtectionUntilFirstUserAuthentication`), synchronous when going to the background and at
  the end of a background refresh. Failure exposed by `lastSaveError` (banner at the root).
- `conversations*.json` and the `corrupt-*` copies are excluded from backups.
- Markdown exports: deleted when the preview closes and at launch.

### Chat model menu (INVARIANT)
- Menu source: `GET /api/model/options?include_unconfigured=false` (same inventory as the
  Hermes Desktop picker, authenticated providers by default), read via `apiRoot` so specific to
  each Bot. The `/v1/models` shortcuts (`model_routes`, `moa-*`) stay in the "Raccourcis" (Shortcuts) section.
- The choice is a `{provider, model}` pair: `hermes.modelProvider` + `hermes.model`, sent together
  (`provider` next to `model`) on `/v1/runs` and `/v1/chat/completions`; the Mac always honors an
  explicit `provider`.
- Fallback: without a `provider` (old value, shortcut, free entry in settings) the body has no
  `provider` key and the Mac resolves the model itself. Choosing a shortcut or editing the `Modele` (Model) field
  in settings clears `hermes.modelProvider`.

### Runs
- Cancellation before `startRun` responds: the `runID` is still saved; a user Stop
  stops the run, otherwise the message stays resumable.
- A Stop whose call fails is replayed (foreground, `RunMonitor`); the app does not show
  "stopped" wrongly. A 401 during tracking does not close a message whose run is still going.
- `RunMonitor.refresh`: one run's failure does not stop the processing of the others.
- `Reessayer` (Retry) resends the message's attachments.
- Approvals: `approval.request` → inline card in the thread → `POST /v1/runs/{id}/approval`
  (`once`/`session`/`always`/`deny`); "always" asks for confirmation. Clarifications:
  `POST /v1/runs/{id}/clarify`. Mid-run instruction: `POST /v1/runs/{id}/steer`.
  The waiting notification never contains the command text.
- Rooms: each page of events is merged before advancing the cursor; the rooms of a
  failing host are kept.

### Sessions
- A title renamed offline (`pendingTitle`) is not overwritten by the sync before the Mac
  shows it. No remote deletion without explicit confirmation; a failed `DELETE`
  keeps the task. A fork is never added twice.

### Display and privacy
- Markdown links: `https` only (or `http` to the configured host), confirmation showing the real host;
  Markdown images are never loaded. All rendering goes through `MarkdownText.inline`.
- Copy: `Pasteboard.copy` (`localOnly`, 120 s expiry).
- Opaque mask (dedicated window) as soon as the scene is not active.
- Code and tool results over 20,000 characters: truncated, `Afficher tout` (Show all).
- A state is never conveyed by color alone (symbol + text).

### Widget
- The widget reads the snapshot from the App Group `group.com.attilakrb.hermesclient`. The group is
  NOT declared yet: it must first exist on the developer portal (Identifiers > App Groups,
  then attach it to both App IDs; or tick the capability in Xcode signed in to the account). Then,
  uncomment `properties` under `entitlements` in `project.yml` (xcodegen regenerates the
  `.entitlements`: do not edit them by hand). Without this the widget stays empty; the app works.
- `generatedAt` does not take part in deduplication.

### Mac screens (Routines, Capacites, Mac pages)
- Models: the current provider is listed first and its current model at the top (`ModelOptions.visibleProviders`); the rest keeps the server's order. "Current" = the default model of the targeted profile, not that of a desktop session.
- Mac status, scheduled tasks (`/api/jobs`), skills, tools, models: main API, no management
  token. The targeted Bot is stored under `nav.more.profile` (profile name, never a secret).

### Out of scope for the app
- Files, terminal, git, MCP, providers, configuration and backups of the desktop go through the
  local dashboard, which is not exposed to the iPhone. Any opening = new ADR + security review.

## License

Code under the MIT license (see `LICENSE`). The embedded Oswald and Mona Sans fonts are under the SIL Open Font License
(texts in `HermesClient/Fonts`). Security: see `SECURITY.md`.
