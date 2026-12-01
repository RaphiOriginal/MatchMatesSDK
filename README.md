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
<https://matchmates.ch/docs/api/v1/openapi.yaml>, status: draft) with
[swift-openapi-generator](https://github.com/apple/swift-openapi-generator). Generated code is
committed, so apps using the SDK need no build plugin.

## Installation

```swift
.package(url: "https://github.com/RaphiOriginal/MatchMatesSDK.git", branch: "main")
// target:
.product(name: "MatchMatesSDK", package: "MatchMatesSDK"),
```

## Usage

```swift
import MatchMatesSDK

let client = MatchMatesClient(configuration: .fromMainBundle()) // User-Agent: RacketSports/<version> (<build>)

let compatibility = try await client.checkCompatibility()     // GET /meta, min_client.racketsports
if case .updateRequired = compatibility { /* show update hint, do not write */ }

let group = try await client.connect(groupCode: "ab12-cd34")   // normalised, validated, stored in the Keychain
let spieltage = try await client.activeSpieltage()             // running Spieltage, newest first
let detail = try await client.spieltag(id: spieltage[0].id)    // players, rounds → matches (player ids resolved)
let match = detail.rounds[0].matches[0]                        // check match.editable before offering recording
client.setMe(match.team1[0], in: group)                        // "who am I" (known_player_id), local only

var recorder = MatchRecorder(match: match, scoring: Scoring(deuce: .goldenPoint, bestOf: 3, finalSet: .superTiebreak))
recorder.pointWon(by: .team1)
// … resultSets contains finished games only; makeProtocol() includes every point.

let queue = UploadQueue()                         // persisted, retried, idempotent via upload_id
await queue.enqueue(recorder.makeResultSubmission())
await queue.enqueue(recorder.makeDetailsSubmission())
for outcome in await queue.flush(using: client) {
    switch outcome {
    case .conflict(let mine, let current?):          // 409 conflict → let the user choose
        await queue.enqueue(mine.rebased(on: current)) // "keep mine"
    case .lineupChanged: break                        // 409 lineup_changed → point to the web
    case .locked(_, let reason): break                // 423 spieltag_completed / prelim_closed; details still uploaded
    default: break
    }
}
```

## Contract rules implemented

- Base URL `https://matchmates.ch/api/v1`. Group code only in `X-Group-Code`, never in the path; refused for hosts other than `matchmates.ch`.
- Group codes are normalised (letters and digits only, uppercased) and checked against the alphabet `23456789ABCDEFGHJKMNPQRSTUVWXYZ`. On 404 `group_not_found` the stored code is discarded.
- Errors are decided by the machine-readable `code` (`group_not_found`, `not_found`, `conflict`, `lineup_changed`, `payload_too_large`, `invalid_request`, `locked`, `client_outdated`, `rate_limited`); unknown codes fall back to the HTTP status. `Retry-After` is honoured.
- Unknown JSON fields are ignored; enum-like values (`status`, `sport`, `result_format`, `scoring`, `deuce`, `reason`, …) are open and map to `.unknown(String)`.
- Matches reference players by id; the SDK resolves them via the Spieltag's `players` (and keeps the loaded players for 409 responses).
- `upload_id` per upload (`replayed` is a success); `base` + `team1`/`team2` for conflict and lineup detection; 0:0 sets are dropped.
- Details: `format_version` next to `protocol`; format 1 with `started_at`, `scoring` (`deuce`, `tiebreak_at` or `null`, `best_of`, `final_set`: `full` / `super_tiebreak`), `players`, `points` (max. 2000). Max 256 KB. `evaluated: false` is a success.
- Only finished games are sent as result (4:3 at 30:15 → 4:3).
- "Who am I" is stored per group under a hash of the group code, never the code itself.

## Regenerating the client

```bash
Scripts/generate.sh
```

## Tests

```bash
swift test
```

## Demo app

Open `Demo/MatchMatesDemo.xcodeproj` and run on an iOS 18 simulator. It starts against the mock
server (demo code `MATCH234`); switch to `matchmates.ch` in the Developer tab once v1 is live.
The Developer tab triggers another stored result (409 `conflict`), lineup changes, completed
Spieltage and closed preliminary rounds (423), minimum version (426), rate limits (429),
offline mode, and shows the request log and stored protocols.
