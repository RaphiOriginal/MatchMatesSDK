# Changelog

## 0.2.1 – 2026-12-09

- **Point protocol without a tie-break**: `scoring.tiebreak_at` is now sent as `null` when `Scoring.tiebreakAt` is `nil` (such as one open set ended by hand). Before, the key was left out, and the server refused the protocol with 422, because the field is required.

## 0.2.0 – 2026-12-09

- **Request log**: one line per request in the unified log (`ch.matchmates.sdk` / `network`) with method, path, status, error `code`, duration, `upload_id`, and from upload answers `replayed`, `evaluated: false` and `Retry-After`; never the group code or bodies. `MatchMatesConfiguration.logsRequests` turns it off, `requestLogHandler` hands every `MatchMatesRequestLog` to the app.

## 0.1.0 – 2026-12-01

### What's in it
- **`MatchMatesClient`** for API v1 (live at `https://matchmates.ch/api/v1` since 20.11.2026): compatibility check (`/meta`), group, running Spieltage, Spieltag details, result and point-protocol uploads, typed `MatchMatesError`.
- **Several groups**: group codes are kept only in the Keychain (this device only), one active group, switch / add / remove; a group the server no longer knows is removed automatically.
- **`MatchRecorder`**: padel scoring (deuce / golden point, tiebreak, super tiebreak) and the point protocol, format 1.
- **`UploadQueue`**: offline queue with idempotent retries; every upload goes to its own group.
- **`wipeAllData()`** for logout and reset flows.
- **Privacy manifest** (`PrivacyInfo.xcprivacy`) bundled, plus App Store, privacy policy and data-deletion notes in the README.
- **`MatchMatesMock`**: in-process mock server with the contract's edge cases (409, 423, 426, 429, offline) and a demo app.

### Tests
57 tests, including 19 against the 22 shared contract fixtures from matchmates.ch.

### Why 0.x
The API contract is still marked draft until its review is done. Until 1.0.0, a minor version may contain breaking changes.
