import Foundation

/// How deuce is resolved in a game.
public enum DeuceRule: OpenEnum {
    /// Classic advantage until one team leads by two.
    case advantage
    /// At the first deuce the next point wins the game.
    case goldenPoint
    /// Two advantages are played; at the third deuce the next point wins.
    case starPoint
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "advantage": self = .advantage
        case "golden_point": self = .goldenPoint
        case "star_point": self = .starPoint
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .advantage: "advantage"
        case .goldenPoint: "golden_point"
        case .starPoint: "star_point"
        case .unknown(let value): value
        }
    }
}

/// How the deciding set of a best-of-3 match is played.
public enum FinalSet: OpenEnum {
    /// A regular third set.
    case full
    /// Match tie-break to 10 instead of a third set.
    case superTiebreak
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "full": self = .full
        case "super_tiebreak": self = .superTiebreak
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .full: "full"
        case .superTiebreak: "super_tiebreak"
        case .unknown(let value): value
        }
    }
}

/// Scoring set by the players in the app; MatchMates does not prescribe it.
public struct Scoring: Hashable, Sendable, Codable {
    public var deuce: DeuceRule
    /// Games each at which a tie-break is played (usually 6). `nil` = no tie-break.
    public var tiebreakAt: Int?
    /// 1 or 3; `nil` = open-ended (e.g. a timed match ended by hand).
    public var bestOf: Int?
    public var finalSet: FinalSet?

    public init(deuce: DeuceRule = .goldenPoint, tiebreakAt: Int? = 6, bestOf: Int? = nil, finalSet: FinalSet? = nil) {
        self.deuce = deuce
        self.tiebreakAt = tiebreakAt
        self.bestOf = bestOf
        self.finalSet = finalSet
    }

    enum CodingKeys: String, CodingKey {
        case deuce
        case tiebreakAt = "tiebreak_at"
        case bestOf = "best_of"
        case finalSet = "final_set"
    }
}

/// Spieltag player ids per slot.
public struct ProtocolPlayers: Hashable, Sendable, Codable {
    public var t1p1: String
    public var t1p2: String
    public var t2p1: String
    public var t2p2: String

    public init(t1p1: String, t1p2: String, t2p1: String, t2p2: String) {
        self.t1p1 = t1p1
        self.t1p2 = t1p2
        self.t2p1 = t2p1
        self.t2p2 = t2p2
    }

    public init(match: Match) {
        self.init(
            t1p1: match.player(in: .t1p1)?.id ?? "",
            t1p2: match.player(in: .t1p2)?.id ?? "",
            t2p1: match.player(in: .t2p1)?.id ?? "",
            t2p2: match.player(in: .t2p2)?.id ?? ""
        )
    }
}

/// One point of the protocol (format version 1).
public struct ProtocolPoint: Hashable, Sendable, Codable {
    /// Seconds since match start.
    public var t: Double
    public var wonBy: Team
    public var servingTeam: Team
    public var server: PlayerSlot
    public var breakPoint: Bool
    public var tiebreak: Bool
    public var endsGame: Bool
    /// 1-based set number.
    public var set: Int

    public init(
        t: Double, wonBy: Team, servingTeam: Team, server: PlayerSlot,
        breakPoint: Bool, tiebreak: Bool, endsGame: Bool, set: Int
    ) {
        self.t = t
        self.wonBy = wonBy
        self.servingTeam = servingTeam
        self.server = server
        self.breakPoint = breakPoint
        self.tiebreak = tiebreak
        self.endsGame = endsGame
        self.set = set
    }

    enum CodingKeys: String, CodingKey {
        case t
        case wonBy = "won_by"
        case servingTeam = "serving_team"
        case server
        case breakPoint = "break_point"
        case tiebreak
        case endsGame = "ends_game"
        case set
    }
}

/// The raw point protocol uploaded to `PUT /matches/{id}/details`.
///
/// MatchMates stores the raw protocol, not computed figures, so new statistics
/// can be derived later for old matches too.
public struct DetailProtocol: Hashable, Sendable, Codable {
    public static let currentFormatVersion = 1
    /// Maximum upload size accepted by the server.
    public static let maximumUploadBytes = 256 * 1024
    /// Maximum number of points in a format-1 protocol.
    public static let maximumPoints = 2000

    /// Sent next to the protocol as `format_version`, not inside it.
    public var formatVersion: Int = DetailProtocol.currentFormatVersion
    public var startedAt: Date?
    public var scoring: Scoring
    public var players: ProtocolPlayers
    public var points: [ProtocolPoint]

    public init(
        formatVersion: Int = DetailProtocol.currentFormatVersion,
        startedAt: Date? = nil,
        scoring: Scoring, players: ProtocolPlayers, points: [ProtocolPoint]
    ) {
        self.formatVersion = formatVersion
        self.startedAt = startedAt
        self.scoring = scoring
        self.players = players
        self.points = points
    }

    enum CodingKeys: String, CodingKey {
        case startedAt = "started_at"
        case scoring, players, points
    }

    /// Encoder for the wire format (ISO 8601 dates).
    static var wireEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
