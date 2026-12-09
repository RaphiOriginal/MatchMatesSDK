import Foundation
import HTTPTypes
import OpenAPIRuntime
import os

/// One request to MatchMates, as the SDK logs it.
///
/// Never contains the group code, request or response bodies, or player data: only the method,
/// the path (ids of Spieltage and matches), the outcome and, for uploads, the `upload_id`.
public struct MatchMatesRequestLog: Sendable, Hashable, CustomStringConvertible {
    public enum Outcome: Sendable, Hashable {
        /// The server answered. `errorCode` is the machine-readable `code` of an error response.
        case response(status: Int, errorCode: String?)
        /// No answer: offline, timeout, untrusted host, …
        case failed(reason: String)
    }

    public var method: String
    /// Path below the API base URL, with query, e.g. `/matches/<id>/result`.
    public var path: String
    public var outcome: Outcome
    public var durationMilliseconds: Int
    /// `upload_id` of a result or details upload.
    public var uploadId: String?
    /// Size of the request body in bytes, if any.
    public var requestBytes: Int?

    public var isFailure: Bool {
        switch outcome {
        case .response(let status, _): !(200..<300).contains(status)
        case .failed: true
        }
    }

    /// `PUT /matches/<id>/result → 409 conflict (182 ms, upload_id <uuid>, 412 B)`
    public var description: String {
        var details = ["\(durationMilliseconds) ms"]
        if let uploadId { details.append("upload_id \(uploadId)") }
        if let requestBytes { details.append("\(requestBytes) B") }
        let result = switch outcome {
        case .response(let status, let code?): "\(status) \(code)"
        case .response(let status, nil): "\(status)"
        case .failed(let reason): "failed: \(reason)"
        }
        return "\(method) \(path) → \(result) (\(details.joined(separator: ", ")))"
    }
}

/// Logs every request after `HeadersMiddleware` ran, so it never sees the group code.
///
/// Placed first in the middleware chain: it receives the request before the headers are added.
struct LoggingMiddleware: ClientMiddleware {
    static let logger = Logger(subsystem: "ch.matchmates.sdk", category: "network")
    /// Bodies are read only up to this size to find `upload_id` or the error `code`.
    static let inspectedBodyLimit = 512 * 1024

    let configuration: MatchMatesConfiguration

    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard configuration.logsRequests || configuration.requestLogHandler != nil else {
            return try await next(request, body, baseURL)
        }
        let start = ContinuousClock.now
        var entry = MatchMatesRequestLog(
            method: request.method.rawValue,
            path: request.path ?? "/",
            outcome: .failed(reason: "unknown"),
            durationMilliseconds: 0
        )

        var body = body
        if let original = body {
            let data = try await Data(collecting: original, upTo: Self.inspectedBodyLimit + 1_024 * 1_024)
            entry.requestBytes = data.count
            entry.uploadId = Self.string("upload_id", in: data)
            body = HTTPBody(data)
        }

        do {
            var (response, responseBody) = try await next(request, body, baseURL)
            var errorCode: String?
            if !(200..<300).contains(response.status.code), let original = responseBody {
                let data = try await Data(collecting: original, upTo: 2 * 1_024 * 1_024)
                errorCode = Self.errorCode(in: data)
                responseBody = HTTPBody(data)
            }
            entry.outcome = .response(status: response.status.code, errorCode: errorCode)
            entry.durationMilliseconds = Self.milliseconds(since: start)
            emit(entry)
            return (response, responseBody)
        } catch {
            entry.outcome = .failed(reason: Self.reason(for: error))
            entry.durationMilliseconds = Self.milliseconds(since: start)
            emit(entry)
            throw error
        }
    }

    private func emit(_ entry: MatchMatesRequestLog) {
        configuration.requestLogHandler?(entry)
        guard configuration.logsRequests else { return }
        // Ids and status codes are not personal data; everything else stays out of the log.
        let line = entry.description
        switch entry.outcome {
        case .response(let status, _) where (200..<300).contains(status):
            if entry.method == "GET" {
                Self.logger.info("\(line, privacy: .public)")
            } else {
                Self.logger.notice("\(line, privacy: .public)") // uploads are kept in the persisted log
            }
        case .response:
            Self.logger.error("\(line, privacy: .public)")
        case .failed:
            Self.logger.error("\(line, privacy: .public)")
        }
    }

    static func string(_ key: String, in data: Data) -> String? {
        guard data.count <= inspectedBodyLimit,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object[key] as? String
    }

    static func errorCode(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["code"] as? String
    }

    /// A short, non-personal reason: the error case or the `URLError` code, never a message with URLs.
    static func reason(for error: any Error) -> String {
        if let error = error as? MatchMatesError, case .untrustedHost = error { return "untrusted host" }
        let underlying = (error as? ClientError)?.underlyingError ?? error
        if let error = underlying as? MatchMatesError, case .untrustedHost = error { return "untrusted host" }
        if let error = underlying as? URLError { return "URLError \(error.code.rawValue)" }
        let nsError = underlying as NSError
        return "\(nsError.domain) \(nsError.code)"
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = ContinuousClock.now - start
        return Int(duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }
}
