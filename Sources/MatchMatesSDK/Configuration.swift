import Foundation

/// Static configuration of a `MatchMatesClient`.
public struct MatchMatesConfiguration: Sendable {
    /// Production server (base path of API v1).
    public static let productionURL = URL(string: "https://matchmates.ch/api/v1")!

    public var serverURL: URL
    /// Product token of the `User-Agent` header, e.g. `RacketSports`.
    public var appName: String
    /// Marketing version, compared with `min_client.racketsports`.
    public var appVersion: String
    public var appBuild: String
    /// Hosts allowed to receive the group code. Defaults to matchmates.ch and its subdomains.
    public var trustedHosts: Set<String>
    /// Writes one line per request to the unified log (subsystem `ch.matchmates.sdk`, category
    /// `network`): method, path, status, error `code`, duration and `upload_id`. Never the group
    /// code or any body.
    public var logsRequests: Bool
    /// Called with every request, for example to keep the last uploads in the app's own diagnostics.
    public var requestLogHandler: (@Sendable (MatchMatesRequestLog) -> Void)?

    public init(
        serverURL: URL = MatchMatesConfiguration.productionURL,
        appName: String = "RacketSports",
        appVersion: String,
        appBuild: String,
        trustedHosts: Set<String> = ["matchmates.ch"],
        logsRequests: Bool = true,
        requestLogHandler: (@Sendable (MatchMatesRequestLog) -> Void)? = nil
    ) {
        self.serverURL = serverURL
        self.appName = appName
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.trustedHosts = trustedHosts
        self.logsRequests = logsRequests
        self.requestLogHandler = requestLogHandler
    }

    /// Reads version and build from the main bundle's Info.plist.
    public static func fromMainBundle(appName: String = "RacketSports", serverURL: URL = productionURL) -> Self {
        let info = Bundle.main.infoDictionary ?? [:]
        return Self(
            serverURL: serverURL,
            appName: appName,
            appVersion: info["CFBundleShortVersionString"] as? String ?? "0.0.0",
            appBuild: info["CFBundleVersion"] as? String ?? "0"
        )
    }

    /// `RacketSports/<version> (<build>)`
    public var userAgent: String { "\(appName)/\(appVersion) (\(appBuild))" }

    /// `<version> (<build>)`, sent as `source_version`.
    public var sourceVersion: String { "\(appVersion) (\(appBuild))" }

    func isTrusted(host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return trustedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// Minimal semantic version comparison ("1.4" < "1.4.1" < "1.10").
public struct SemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let components: [Int]

    public init(_ string: String) {
        components = string
            .split(separator: " ").first.map(String.init).map { $0.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } } ?? [0]
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let l = index < lhs.components.count ? lhs.components[index] : 0
            let r = index < rhs.components.count ? rhs.components[index] : 0
            if l != r { return l < r }
        }
        return false
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { !(lhs < rhs) && !(rhs < lhs) }

    public func hash(into hasher: inout Hasher) {
        var trimmed = components
        while trimmed.last == 0 { trimmed.removeLast() }
        hasher.combine(trimmed)
    }

    public var description: String { components.map(String.init).joined(separator: ".") }
}
