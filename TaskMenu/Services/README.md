# Services

Services isolate external systems and side effects from views. Keep protocols narrow and inject concrete implementations through `AppState` or service initializers.

## Files

- `GoogleAuthService.swift` - `@MainActor` OAuth 2.0 PKCE flow, web-auth callback parsing, token exchange/revocation, Keychain-backed token loading, and signed-in account email loading. Conforms to `AccessTokenProviding`. On `init`, runs `KeychainMigration` to move any legacy-location tokens into the shared Keychain access group (a safe no-op when unsigned/no group is resolved), and holds both the current-location `keychain` (shared group when resolved) and the always-legacy `legacyKeychain` so `signOut()`/`disconnect()` clear both locations.
- `GoogleTasksAPI.swift` - `actor` REST client for Google Tasks lists, tasks, subtask creation, updates, deletes, pagination, and status-only completion (`setTaskCompleted`). Depends on `any AccessTokenProviding` rather than the concrete `GoogleAuthService`; a convenience `init(authService:)` keeps existing call sites (e.g. `AppState`) compiling. Its default session, `URLSession.googleAPI` (also the default for `GoogleAuthService` and `GoogleTokenRefresher`), gives up after 15 s without data instead of URLSession's 60 s, so an unreachable network fails fast.
- `TasksAPIProtocol.swift` - async API contract used by `AppState`, production API code, demo/testing fakes, and unit-test doubles. `setTaskCompleted(listId:taskId:)` has a default implementation (fetch, mark completed, `updateTask`) so conformers that don't override it — `DemoTasksAPI`, the `--testing-window` fake, and test doubles — keep compiling and behaving correctly unmodified; `GoogleTasksAPI` overrides it with a real status-only PATCH.
- `AccessTokenProviding.swift` - narrow `Sendable` async token protocol (`func validAccessToken() async throws -> String`) consumed by `GoogleTasksAPI`. Foundation-only so it compiles into `TaskMenuWidget`. `GoogleAuthService` (interactive, app) and `WidgetGoogleAccessTokenProvider` (refresh-only, extension) both conform.
- `GoogleTokenRefresher.swift` - extension-safe (Foundation only) refresh-token request building and response/error policy shared by `GoogleAuthService` and `WidgetGoogleAccessTokenProvider`, so the "definitive rejection" rule (`invalid_grant`/`invalid_client` on 400/401 clears credentials; 429/5xx/decode/network failures preserve them) lives in exactly one place.
- `WidgetGoogleAccessTokenProvider.swift` - `actor`, refresh-only `AccessTokenProviding` for `TaskMenuWidget`. Reads/writes the shared Keychain access group only (never the legacy location — migration is the containing app's job), coalesces concurrent same-process refreshes, preserves the existing refresh token when Google omits a replacement, drops an answer that arrives after TaskMenu signed out or in again, and never presents UI.
- `KeychainMigration.swift` - one-time coordinator that copies OAuth Keychain items from the app's legacy default location to the shared access group, with explicit per-key states (`KeychainItemMigrationState`) rather than logic buried in query construction. Verifies each shared write by reading it back before deleting the legacy copy; shared copies always win when both exist. Not part of the `TaskMenuWidget` target — migration is exclusively the containing app's responsibility.
- `GoogleAccountStore.swift` - the signed-in accounts and where each one's tokens live, in one Keychain location: adding, removing, reordering, the default, identifying the first slot's account, and clearing one account's credentials. Foundation-only, shared to `TaskMenuWidget`. See "Several Accounts" below.
- `LaunchAtLoginService.swift` - `LaunchAtLoginServicing`, the main-actor protocol Settings uses for the "Launch at login" switch (status, register, unregister, open Login Items settings), and `SystemLaunchAtLoginService`, the production `SMAppService.mainApp` implementation. `SettingsWindowController` takes it as an init parameter; the `--testing-window` launch injects an in-memory fake from `TaskMenuApp.swift` so the temporary build is never registered as a real login item.
- `GoogleAccountProvider.swift` - `GoogleAccountProviding`, where `AppState` gets its accounts from, and `KeychainGoogleAccountProvider`.
- `AccountRoutingTasksAPI.swift` - the Tasks client over all accounts, and `AccountSignInError`.
- `GlobalShortcutServices.swift` - the two protocols behind the global shortcut, `GlobalHotKeyRegistering` and `SystemShortcutChecking`. Mac only: `GlobalHotKeyService.swift` registers it with Carbon's `RegisterEventHotKey`, which needs no permission in the sandbox, and `SystemShortcutService.swift` reads the shortcuts macOS itself uses. An app's own menu shortcuts can't be detected.
- `DemoTasksAPI.swift` - `actor` in-memory sample data (Today/Work/Personal) backing demo mode; no network, no credentials, and mutations are discarded when the demo ends; `createTaskList` appends an in-memory list that lasts for the demo session, `renameTaskList`/`deleteTaskList` change or drop one, and `moveTask` honors `destinationListId` by moving the task tree between its in-memory lists (`tasksMovingTaskTree`), first among the destination's root tasks. Seeded positions use Google's 20-digit zero-padded format, and `createTask` mirrors the real API by storing the new task first among its siblings with the group renumbered (`tasksWithCreatedTask(_:in:)`), so demo mode reproduces the stale-position ordering the live account shows. Seeded tasks carry varied `updated` times, and `createTask`/`updateTask` stamp `updated` with the current time like the real API, so "Last modified" reorders the sample lists and moves an edited task to the top.
- `SoftwareUpdateService.swift` - Sparkle updater for the direct download: readiness and the automatic-check setting for Settings, carrying over the old update-check choice, and bringing an update found in the background to the front. The whole file is behind `#if DIRECT_DOWNLOAD_BUILD`.
- `StoreKitTipSeller.swift` - `TipSelling` with StoreKit 2: the three consumable tips, purchases (cancelled, pending, offline, not allowed, unverified) and the `Transaction.updates` listener that finishes tips approved later. Created at launch in menu bar mode. Not compiled under `DIRECT_DOWNLOAD_BUILD`.
- `KeychainService.swift` - Sendable wrapper around Security framework item CRUD. An explicit `accessGroup` targets only that group in the data-protection keychain (device-only accessibility); no group targets only the file-based login keychain used by the released pre-widget app. Never issue an unqualified data-protection query: omitting the access group searches every accessible group, so legacy cleanup could delete shared credentials. Only `KeychainMigration` moves items between these disjoint locations. `save` changes an existing item in place (`SecItemUpdate`) and adds it only when there is none, so the widget never reads in between and finds nothing. `deleteAll()` removes every item of the service in its location, whatever its name. `KeychainItemClient` holds the Security calls, so tests can check them. Shared to `TaskMenuWidget`.
- `PendingEditStore.swift` - `PendingEditSnapshot` (schema version, account email, queue, conflicts, and `kept`: edits of an expired session whose account is not known yet, or is another one and the user has not decided), `OtherAccountEdits` (what the question about those says), the synchronous `PendingEditStoring` protocol, `NoOpPendingEditStore` (the `AppState` default), and `FilePendingEditStore`, one atomically written `PendingEdits.json` under `Application Support/<bundle id>/` (not Caches: it holds edits Google has not received). Corrupt or newer-schema files load as nil and are renamed to `PendingEdits-unreadable-<time>.json` beside it, never deleted, since they hold the user's unsent edits. `clearQueue()` (the queue was sent) removes only `PendingEdits.json`; `clear()` (sign-out, or the user deleting another account's edits) removes the files set aside too.
- `NetworkPathMonitor.swift` - `NetworkPathMonitoring` (the `AppState` seam), `SystemNetworkPathMonitor` (forwards a `NetworkPathSource` to the main actor, drops repeats, nothing after `stop()`), and `NWPathNetworkSource` over `NWPathMonitor`; only `.satisfied` counts as usable. A usable path does not prove Google is reachable, so `AppState` also treats a failed request as offline.
- `TaskCacheStore.swift` - `TaskCacheSnapshot` (schema version, account email, save time, task lists, fully fetched tasks per list, and each list's own fetch time, `savedAtByListID`, optional so older files still load), the synchronous `TaskCacheStoring` protocol, `NoOpTaskCacheStore` (the `AppState` default for tests and `--testing-window`), and `FileTaskCacheStore`, one atomically written JSON file under `Caches/<bundle id>/`. Corrupt, unreadable, or newer-schema files load as nil and are removed. Only the production `AppState()` in `TaskMenuAppDelegate` passes a `FileTaskCacheStore`; `--testing-window` gets one (in a temporary directory) only with `--offline`, through `TaskMenuAppDelegate.testingWindowTaskCacheStore(arguments:)`.
- `AlertService.swift` - `InAppAlert` (icon, title, message, and buttons with a cancel, destructive or regular role) and `AlertService`, the main-actor owner of the one question the popover asks at a time. `AppState.alerts` is the shared instance. `present(_:onAnswer:)` calls back once with the pressed button and refuses a second question while one shows; `dismiss(_:)`/`dismissCurrent()` take a question down unanswered. It holds no views: `TaskPopoverViewController` draws `current`. Use it, not `NSAlert` or a sheet, for anything asked from the popover: another window closes the transient popover.
- `DueDateNotificationService.swift` - UserNotifications abstraction and due-date reminder syncing.
- `MetricKitService.swift` - local persistence of delivered and past MetricKit payloads.

## OAuth And Token Handling

- `GoogleAuthService` stays on the main actor because `ASWebAuthenticationSession` and presentation context are UI-facing.
- Store access tokens, refresh tokens, expiration, and signed-in account display metadata in Keychain through `KeychainServiceProtocol`. New writes always go to the current-location `keychain` (the shared access group in signed builds).
- `validAccessToken()` is the gateway for API calls, declared by `AccessTokenProviding`. Do not let API clients read token properties directly.
- Refresh-token request building and the definitive-rejection policy live in `GoogleTokenRefresher`, not in `GoogleAuthService` itself, so `WidgetGoogleAccessTokenProvider` shares the identical policy.
- `GoogleAuthService` creates its token refresher lazily on the first refresh, so constructing it with in-memory storage does not require OAuth configuration. Testing-window launches inject both Keychain locations and a disabled migration coordinator.
- Reject an explicit token-exchange `scope` that omits full Google Tasks access before saving credentials or loading the profile. When `scope` is omitted, the Tasks API remains the permission guard.
- Load the signed-in account email through Google's OpenID Connect userinfo endpoint after requesting `openid email`.
- Callback parsing must validate scheme, path, state, Google error responses, and non-empty authorization code.

## Shared Keychain And Migration

- The released pre-widget app has no `application-identifier` entitlement, so data-protection writes fell back to the file-based login keychain. That file-based location is the migration source. Legacy operations must never query the data-protection keychain without an access-group restriction: such queries can match shared credentials even though they omit the group's name.
- `KeychainMigration` copies each known key (access token, refresh token, expiration, account profile) from that legacy location to the shared access group resolved from `SharedConstants.keychainAccessGroup`, verifying with a read-back before deleting the legacy copy. It concerns only the first slot: added accounts never had a legacy copy. It is a safe no-op whenever the shared group is unresolved (unsigned dev/CI builds), and idempotent/resumable across a crash between any two item writes.
- `GoogleAuthService.init` runs migration automatically before loading tokens. `signOut()`/`disconnect()` clear both the current (`keychain`) and `legacyKeychain` locations so an old token can never resurrect a session.
- iOS has one Keychain and never had a legacy location, so `KeychainService.legacyLoginKeychain` is nil there, which skips migration and the legacy half of sign-out. A no-group store on iOS also matches the shared items, and cleaning it up would delete the sign-in.
- `WidgetGoogleAccessTokenProvider` only ever reads/writes the shared group; it has no reference to a legacy-location `KeychainServiceProtocol` at all.

## Several Accounts

`AppState` holds one `GoogleAccountSession` per account. `GoogleAccountProviding` (the Keychain through `KeychainGoogleAccountProvider`) lists, adds and removes them, and `AccountRoutingTasksAPI` sends each request to the account whose list it is about. With one account it passes everything through, except a request that names another account, such as one just removed.

- `GoogleAuthService.signInAnotherAccount(email:)` stores nothing: the tokens go to `GoogleAccountStore.addAccount` only once Google has said whose they are.
- One account's refused sign-in arrives as `AccountSignInError`, so only that account's session ends. With a single account it is the plain `APIError`, which signs the app out.
- The widget uses the default account (`GoogleAccountStore.widgetSlot`).
- Storage:

- **First slot:** the four original items (`access_token`, `refresh_token`, `token_expiration`, `account_profile`). They never move, so an older build stays signed in to that account. It is only a storage place; the order and the default are separate.
- **Added accounts:** `access_token.<id>`, `refresh_token.<id>` and `token_expiration.<id>`, where the id is the OpenID `sub`, never the email.
- **`accounts`:** the list, order, default and emails, and which account has the first slot. No tokens. Only the app writes it; the widget writes only the token items of the account it refreshes.
- Write tokens before `accounts` when adding, and delete them before updating `accounts` when removing.
- An `accounts` item that can't be read is an error, never an empty list: don't replace it with a new one. Only signing out of everything deletes it.
- An older build can sign in to another account in the first slot. It drops `sub` from `account_profile`, so `firstSlotNeedsIdentification()` is true until `refreshAccountProfile()` has asked Google and corrected the list. Do that before adding an account or using the list.
- A rejected refresh clears only that account's credentials, in the app and the widget. The account stays listed, without tokens. Never call `deleteAll()` for one account: `signOut()` and `disconnect()` use it to remove everything, including token items an interrupted change left behind.

## Google Tasks API

- Keep `GoogleTasksAPI` actor-isolated and conforming to `TasksAPIProtocol`.
- Use typed model decoding for responses. Avoid hand-parsing JSON except for small request bodies where the current code already uses dictionaries.
- Map structured 403 scope errors (`ACCESS_TOKEN_SCOPE_INSUFFICIENT` or legacy global `insufficientPermissions`) to `APIError.insufficientScope`; preserve other 403 responses as server errors. `AppState` clears the unusable session and asks the user to grant Tasks access.
- Preserve pagination for `listTasks` and `listTaskLists`; both loop on `nextPageToken` with `maxResults=100`.
- `createTaskList(title:)` posts `{"title": …}` to `/users/@me/lists` and decodes the returned `TaskList`; `renameTaskList(listId:title:)` sends a PATCH with only `{"title": …}` to `/users/@me/lists/{id}`, and `deleteTaskList(listId:)` a DELETE to the same URL (Google refuses to delete the default list).
- `listTasks` does not request assigned tasks with `showAssigned` today. Add that intentionally if assigned Workspace tasks become product scope.
- Subtask creation uses the optional `parent` query parameter on `createTask`.
- `moveTask` posts to the `/move` endpoint with optional `parent` and `previous` query parameters; omitting `parent` moves the task to the top level and omitting `previous` places it first among its siblings. The optional `destinationListId` becomes the `destinationTasklist` query parameter, moving the task out of `listId`; `parent`/`previous` then refer to the destination list. Google rejects moving recurring tasks between lists; that error surfaces through `errorMessage`. The four-argument overload in the protocol extension is the same-list move.
- For task updates, send nullable `notes` and `due` values when clearing fields.
- Send `deadline` only through `updateTask(listId:taskId:task:changesDeadline:)` with `changesDeadline` true; `null` clears it (Google accepts `{}` but keeps the deadline).
- `setTaskCompleted(listId:taskId:)` sends a PATCH whose body contains only `{"status": "completed"}` and returns the decoded, authoritative `TaskItem` — used by the widget's completion intent so it never needs notes or a full task payload.

## Notifications And Metrics

- Due-date notifications are list-scoped using `DueDateNotificationService.identifier(forTaskID:listID:)`; `removeNotifications(forListID:)` removes a deleted list's pending and delivered reminders by `identifierPrefix(forListID:)`, including tasks the app never loaded.
- Notification sync removes stale pending notifications for the active list; delivered notifications are removed only for tasks that are completed, gone, or no longer dated — never for still-incomplete overdue tasks. Sync work is serialized internally (FIFO), and at most 60 requests are scheduled per sync (soonest fire dates first) to stay under the system's 64-pending cap.
- Under XCTest the default notification center does nothing, so an `AppState` built with its default services never asks for permission. `KeychainService` and the default widget publisher are kept apart the same way.
- Reminder timing is 9 AM local time for future due dates, or an immediate short interval when today's 9 AM has passed.
- MetricKit payloads are written under Application Support. Leave upload behavior unimplemented unless privacy and consent are explicitly handled.

## Software Updates

- Only `project-direct.yml` links Sparkle and defines `DIRECT_DOWNLOAD_BUILD`. `TaskMenu.xcodeproj` has no updater, for App Review guideline 2.4.5(vii), and building the `AppStore` configuration with Sparkle is a compile error.
- `SoftwareUpdateService.shared` starts Sparkle's daily check when it is created, which the app delegate does at launch. Unit tests, `--testing-window` and builds without a feed URL and public key get an inert service.
- Sparkle owns the schedule, the download, signature checks, installing and its own windows. Don't add `com.apple.security.cs.*` exceptions to make an update work.
- The feed, key and release steps are under "In-app updates" in `docs/RELEASING.md`.

## Demo Mode

- `AppState.enterDemoMode()` swaps `api` from the account-backed client to `DemoTasksAPI` and marks the session signed in; `exitDemoMode()` restores the live client. `authService` is never touched, so stored credentials survive a demo session.
- Demo mode is entered only from the signed-out screen. Stored tokens make `authService.isSignedIn` true, which blocks entry by design.
- Notification syncing is suppressed while in demo mode, so sample due dates never schedule real reminders.

## Testing Hooks

- Prefer protocol injection over conditional production logic.
- Use test doubles for keychain, web authentication, URL loading, launch at login, and notification center behavior.
- The `--testing-window` fake Tasks API lives in `Testing/TestingWindowFakes.swift` and implements `createTaskList`, `renameTaskList`, `deleteTaskList` (refusing the first list, like Google's default) and cross-list `moveTask` in memory like `DemoTasksAPI`; keep production services injectable instead of adding testing-window branches here.
