import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Adds `User-Agent` and `X-Group-Code` and refuses to send the code to untrusted hosts.
struct HeadersMiddleware: ClientMiddleware {
    static let groupCodeField = HTTPField.Name("X-Group-Code")!

    let configuration: MatchMatesConfiguration
    let groupCode: String?

    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields[.userAgent] = configuration.userAgent
        if let groupCode {
            guard configuration.isTrusted(host: baseURL.host()) else {
                throw MatchMatesError.untrustedHost(baseURL.host() ?? baseURL.absoluteString)
            }
            request.headerFields[Self.groupCodeField] = groupCode
        }
        return try await next(request, body, baseURL)
    }
}
