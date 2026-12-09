# MatchMatesSDK

Swift package for integrating [MatchMates](https://matchmates.ch) into iOS / watchOS apps
(Racket Sports × MatchMates, API v1). Load a match from a running Spieltag, count it, and
upload the result and the point-by-point protocol.

## Products

| Product | Purpose |
| --- | --- |
| `MatchMatesSDK` | Client, models, `MatchRecorder` (padel scoring + protocol v1), `UploadQueue`, Keychain store |
| `MatchMatesMock` | In-process mock server implementing the v1 contract and its edge cases (409, 423, 426, 429, offline) |

The low-level client (`MatchMatesAPI`, internal) is generated from the official contract
[`Sources/MatchMatesAPI/openapi.yaml`](Sources/MatchMatesAPI/openapi.yaml) (downloaded from
<https://matchmates.ch/docs/api/v1/openapi.yaml>; the contract is still marked draft until its
review is done) with
[swift-openapi-generator](https://github.com/apple/swift-openapi-generator). Generated code is
committed, so apps using the SDK need no build plugin.

API v1 is live at `https://matchmates.ch/api/v1` since 20.11.2026; `MatchMatesConfiguration`
uses it by default.

## Installation

```swift
.package(url: "https://github.com/RaphiOriginal/MatchMatesSDK.git", from: "0.2.1")
// target:
.product(name: "MatchMatesSDK", package: "MatchMatesSDK"),
```

Releases follow semantic versioning. While the API contract is still marked draft the SDK stays
at 0.x, so a minor version may contain breaking changes; see [CHANGELOG.md](CHANGELOG.md).

## Usage

```swift
import MatchMatesSDK

let client = MatchMatesClient(configuration: .fromMainBundle()) // User-Agent: RacketSports/<version> (<build>)

let compatibility = try await client.checkCompatibility()     // GET /meta, min_client.racketsports
if case .updateRequired = compatibility { /* show update hint, do not write */ }

let group = try await client.connect(groupCode: "match-234")   // normalised, validated, saved in the Keychain, made active
let spieltage = try await client.activeSpieltage()             // running Spieltage, newest first
let detail = try await client.spieltag(id: spieltage[0].id)    // players, rounds → matches (player ids resolved)
let match = detail.rounds[0].matches[0]                        // check match.editable before offering recording
client.setMe(match.team1[0], in: group)                        // "who am I" (known_player_id), local only

var recorder = MatchRecorder(match: match, scoring: Scoring(deuce: .goldenPoint, bestOf: 3, finalSet: .superTiebreak))
recorder.pointWon(by: .team1)
// … resultSets contains finished games only; makeProtocol() includes every point.

let queue = UploadQueue()                         // persisted, retried, idempotent via upload_id
await queue.enqueue(recorder.makeResultSubmission(), for: group) // uploads go to this group, whatever is active later
await queue.enqueue(recorder.makeDetailsSubmission(), for: group)
for outcome in await queue.flush(using: client) {
    switch outcome {
    case .conflict(let mine, let current?, let groupID): // 409 conflict → let the user choose
        await queue.enqueue(mine.rebased(on: current), groupID: groupID) // "keep mine"
    case .lineupChanged: break                        // 409 lineup_changed → point to the web
    case .locked(_, let reason): break                // 423 spieltag_completed / prelim_closed; details still uploaded
    default: break
    }
}
```

### Several groups

A device can be part of several MatchMates groups. Every group is saved as its own Keychain item;
one of them is active and used whenever a call does not name a group.

```swift
let bern = try await client.connect(groupCode: "SMASH567", activate: false) // add without switching
client.savedGroups                                    // [Group], in the order they were added
client.activeGroup                                    // Group?
try client.activate(bern)                             // switch
let list = try await client.activeSpieltage(in: bern) // or pass a group explicitly
client.remove(bern)                                   // also forgets "who am I"; the next group becomes active
try await client.wipeAllData(including: queue)        // logout / reset: every Keychain item, "who am I" and queued upload
```

A 404 `group_not_found` removes only the group whose code was rejected. Queued uploads keep the
group they were recorded in; uploads of a removed group fail with `.unknownGroup`.

### Request log

Every request writes one line to the unified log, subsystem `ch.matchmates.sdk`, category
`network`:

```
GET /spieltage?status=active → 200 (84 ms)
PUT /matches/<id>/result → 409 conflict (182 ms, upload_id <uuid>, 364 B)
PUT /matches/<id>/result → 200 (95 ms, upload_id <uuid>, 364 B, replayed)
PUT /matches/<id>/details → 200 (140 ms, upload_id <uuid>, 18034 B, not evaluated)
GET /group → 429 rate_limited (40 ms, retry after 5 s)
PUT /matches/<id>/details → failed: URLError -1009 (3 ms, upload_id <uuid>, 18034 B)
```

Reads are logged at `info`, uploads at `notice` (kept on disk) and failures at `error`. A line
holds only the method, the path with Spieltag and match ids, the status, the error `code`, the
duration, the `upload_id` and the body size: never the group code, a body or a player name.
Show them in Console.app (filter `subsystem:ch.matchmates.sdk`) or with
`log show --info --predicate 'subsystem == "ch.matchmates.sdk"'` on a sysdiagnose. For uploads it also says whether the server answered `replayed` or `not evaluated`, and for a
429 how long to wait (`retry after`).

```swift
var configuration = MatchMatesConfiguration.fromMainBundle()
configuration.logsRequests = false                       // turn the system log off
configuration.requestLogHandler = { entry in             // or keep entries yourself
    if entry.isFailure { diagnostics.append(entry.description) }
}
```

## Contract rules implemented

- Base URL `https://matchmates.ch/api/v1`. Group code only in `X-Group-Code`, never in the path; refused for hosts other than `matchmates.ch`.
- Group codes are normalised (letters and digits only, uppercased) and checked against the alphabet `23456789ABCDEFGHJKMNPQRSTUVWXYZ`. On 404 `group_not_found` that saved group is removed.
- Errors are decided by the machine-readable `code` (`group_not_found`, `not_found`, `conflict`, `lineup_changed`, `payload_too_large`, `invalid_request`, `locked`, `client_outdated`, `rate_limited`); unknown codes fall back to the HTTP status. `Retry-After` is honoured.
- Unknown JSON fields are ignored; enum-like values (`status`, `sport`, `result_format`, `scoring`, `deuce`, `reason`, …) are open and map to `.unknown(String)`.
- Matches reference players by id; the SDK resolves them via the Spieltag's `players` (and keeps the loaded players for 409 responses).
- `upload_id` per upload (`replayed` is a success); `base` + `team1`/`team2` for conflict and lineup detection; 0:0 sets are dropped.
- Details: `format_version` next to `protocol`; format 1 with `started_at`, `scoring` (`deuce`, `tiebreak_at` or `null`, `best_of`, `final_set`: `full` / `super_tiebreak`), `players`, `points` (max. 2000). Max 256 KB. `evaluated: false` is a success.
- Only finished games are sent as result (4:3 at 30:15 → 4:3).
- Group codes are kept only in the Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). "Who am I" and the upload queue refer to groups by `Group.id`, a SHA256 hash of the code.

## Privacy and App Store

The SDK has no analytics, no advertising identifiers, no tracking and no third-party services. It
talks only to `matchmates.ch` over HTTPS and needs no user account.

### Data the SDK handles

| Data | Where | Why |
| --- | --- | --- |
| Group codes, group name and sport, active group | Keychain, this device only (`AfterFirstUnlockThisDeviceOnly`) | Access to the group |
| "Who am I" (`known_player_id`) per group | UserDefaults, keyed by a hash of the code | Highlight the user's matches; never sent |
| Unsent results and point protocols, incl. player names | `Application Support/MatchMatesSDK/upload-queue.json` (file protection until first unlock) | Retry uploads after offline play |
| Group code | `X-Group-Code` header to `matchmates.ch` only | Authorisation |
| Match results (sets) and the MatchMates player ids of the four players | Sent to and stored by `matchmates.ch` | Record the result for the group |
| Point protocol (start time, time and winner of every point, server) | Sent to and stored by `matchmates.ch` | Statistics for the group |
| App name, version and build | `User-Agent` and `source_version` | Compatibility check (`min_client`) |
| IP address | Seen by `matchmates.ch` with every request | Inherent to HTTP; rate limiting |
| Request log: method, path with ids, status, duration, `upload_id` | Unified log on the device | Diagnosing uploads; never sent |

MatchMates uses this data only for the statistics of the group and does not pass it on; an
anonymised evaluation across all groups is allowed.

### Deleting data

- **On the device:** `client.remove(group)` deletes one group with its code and "who am I";
  `client.wipeAllData(including:)` deletes everything the SDK stored. Offer at least one of them in
  your app's settings.
- **On matchmates.ch:** a player can have the point protocols (detail data) of their matches
  deleted, for example after leaving the group, by sending an email to MatchMates at
  [hallo@valuetalks.ch](mailto:hallo@valuetalks.ch). MatchMates then deletes it by hand. Results
  and ELO ratings stay; only the detail data is deleted.

### Privacy manifest

The SDK ships `PrivacyInfo.xcprivacy`; Xcode merges it into your app's privacy report
(Product › Archive › Generate Privacy Report). It declares:

- `NSPrivacyTracking`: false, no tracking domains.
- Required reason API `NSPrivacyAccessedAPICategoryUserDefaults` with reason `CA92.1` (data only
  readable by the app itself). If you pass the suite name of an App Group to
  `PlayerIdentityStore(suiteName:)`, add reason `1C8F.1` to your app's own manifest.
- Collected data: *Other User Content* (results, point protocols) and *User ID* (MatchMates player
  ids), both linked to the user, not used for tracking, purpose *App Functionality*.

The dependencies (`swift-openapi-runtime`, `swift-openapi-urlsession`, `swift-http-types`) use no
required reason APIs.

### App Store Connect: App Privacy

Declare at least what the SDK sends, plus whatever your app collects itself:

- **User Content › Other User Content**: collected, linked to the user, not used for tracking,
  purpose *App Functionality*.
- **Identifiers › User ID**: collected, linked to the user, not used for tracking, purpose
  *App Functionality*.

### Privacy policy

Your app needs a privacy policy URL in App Store Connect. Cover at least:

- Which data is sent to MatchMates (results, point protocols, player ids, app version, IP address),
  for what purpose (recording matches for the group), and who operates `matchmates.ch`. Link to
  MatchMates' own privacy policy.
- That the group code is stored only in the device's Keychain and sent only to `matchmates.ch`.
- That "who am I" stays on the device.
- That data is sent only after the user enters a group code, and that no workout, health or
  location data is sent.
- How users delete data: remove a group or wipe all data in the app (on the device), and request
  deletion of the point protocols by email to hallo@valuetalks.ch (see *Deleting data*). Mention
  that results and ELO ratings are kept.
- That the SDK does no tracking or analytics.

### Info.plist, entitlements, export compliance

- **iOS / watchOS:** no usage descriptions, no ATS exceptions and no entitlements are needed.
- **macOS (sandboxed):** `com.apple.security.network.client` (Outgoing Connections).
- **Keychain sharing:** only if you pass an `accessGroup` to `KeychainGroupStore` (for example to
  share groups with a widget or watch extension), add that group to `keychain-access-groups`.
- **Export compliance:** the SDK uses only HTTPS through `URLSession` and SHA256 hashing, which
  are exempt. Unless your app adds its own encryption, set `ITSAppUsesNonExemptEncryption` to
  `NO`.

### App Review

- The app does nothing without a group code, so give App Review one in *App Review Information ›
  Notes* (Guideline 2.1). Use a dedicated test group on `matchmates.ch` with a running Spieltag:
  anyone with the code can see the group, and results the reviewer enters are stored there.
- Explain that the group code is not a login: there are no accounts, so the account deletion
  requirement (Guideline 5.1.1(v)) does not apply. Removing a group and wiping all data are still
  available in the app.
- Make sure the version you submit is at least `min_client.racketsports` from `GET /meta`,
  otherwise the reviewer only sees the update hint.

## Regenerating the client

```bash
Scripts/generate.sh
```

## Tests

```bash
swift test
```

Besides the mock server, the tests run against the shared contract fixtures in
`Tests/MatchMatesSDKTests/Fixtures`: the responses must decode, the requests the SDK builds must
equal `result-request.json` and `details-request.json`, and every error fixture must map to the
right `MatchMatesError`. MatchMates tests against the same files, so a field change turns a test
red on both sides. After the contract changes, refresh them (every `externalValue` in
`openapi.yaml`, from `https://matchmates.ch/docs/api/v1/fixtures/`):

```bash
Scripts/fetch-fixtures.sh
```

## Demo app

Open `Demo/MatchMatesDemo.xcodeproj` and run on an iOS 18 simulator. It starts against the mock
server (demo codes `MATCH234` and `SMASH567`, two groups to switch between). To use the live API,
pick `matchmates.ch` under *Developer › Backend › Server* and connect with the code of the
MatchMates test group.
The Developer tab triggers another stored result (409 `conflict`), lineup changes, completed
Spieltage and closed preliminary rounds (423), minimum version (426), rate limits (429),
offline mode, and shows the request log and stored protocols.
