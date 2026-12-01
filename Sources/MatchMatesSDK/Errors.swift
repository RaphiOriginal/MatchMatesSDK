import Foundation

/// Errors thrown by `MatchMatesClient`. Decisions follow the machine-readable
/// `code` of the v1 error body; unknown codes fall back to the HTTP status.
public enum MatchMatesError: Error, Sendable, Equatable {
    /// No group saved yet (or none active).
    case missingGroupCode
    /// The group is not saved on this device (it was removed).
    case unknownGroup
    /// The code is not 8 characters from `23456789ABCDEFGHJKMNPQRSTUVWXYZ`.
    case invalidGroupCode
    /// The server host is not trusted to receive the group code.
    case untrustedHost(String)
    /// 404 `group_not_found` – the code is wrong or the group was deleted.
    /// The client has already removed the saved group.
    case groupNotFound(message: String)
    /// 404 `not_found` – the Spieltag or match no longer exists in this group.
    case notFound(message: String)
    /// 409 `conflict` – another result was stored in the meantime.
    case conflict(current: Match?, message: String)
    /// 409 `lineup_changed` – the lineup of the match changed.
    case lineupChanged(current: Match?, message: String)
    /// 422 `invalid_request` – do not repeat. `field` names the invalid field, if known.
    case validationFailed(field: String?, message: String)
    /// 423 `locked` – the result is locked (details are still accepted).
    case locked(reason: LockReason, message: String)
    /// 426 `client_outdated` – show an update hint, do not repeat.
    case upgradeRequired(minimumVersion: String?, message: String)
    /// 429 `rate_limited` – retry after `retryAfter` seconds at the earliest.
    case rateLimited(retryAfter: Int?)
    /// 413 `payload_too_large` or the local check – the body exceeds 256 KB.
    case payloadTooLarge
    /// 5xx response.
    case server(statusCode: Int)
    /// Another undocumented status code.
    case unexpectedStatus(Int)
    /// No connection, timeout and other URL loading errors.
    case network(code: Int, description: String)
    /// Encoding/decoding or other client-side failure.
    case client(description: String)

    /// Whether repeating the same request later can succeed.
    public var isRetryable: Bool {
        switch self {
        case .network, .server, .rateLimited: true
        default: false
        }
    }
}

extension MatchMatesError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .missingGroupCode: "No group code has been entered."
        case .unknownGroup: "This group is no longer saved on this device."
        case .invalidGroupCode: "A group code has 8 characters (letters and digits, without 0, O, 1, I, L)."
        case .untrustedHost(let host): "Refusing to send the group code to \(host)."
        case .groupNotFound(let message): message.isEmpty ? "Unknown group code." : message
        case .notFound(let message): message.isEmpty ? "Not found." : message
        case .conflict(_, let message): message.isEmpty ? "A result was entered in the meantime." : message
        case .lineupChanged(_, let message): message.isEmpty ? "The lineup of this match changed." : message
        case .validationFailed(_, let message): message.isEmpty ? "The data was rejected." : message
        case .locked(_, let message): message.isEmpty ? "The result is locked." : message
        case .upgradeRequired(let version, _): "Please update the app\(version.map { " to version \($0) or later" } ?? "")."
        case .rateLimited(let seconds): "Too many requests\(seconds.map { ", retry in \($0) s" } ?? "")."
        case .payloadTooLarge: "The data is larger than 256 KB."
        case .server(let code): "MatchMates server error (\(code))."
        case .unexpectedStatus(let code): "Unexpected response (\(code))."
        case .network(_, let description): description
        case .client(let description): description
        }
    }
}
