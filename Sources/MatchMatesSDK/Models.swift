import Foundation

// MARK: - Open enums
//
// v1 may add enum values without a new API version. Every enum-like value is
// therefore "open": known values get a case, anything else maps to `.unknown`.

/// A string-backed enum that tolerates values it does not know.
public protocol OpenEnum: Hashable, Sendable, Codable, CustomStringConvertible {
    init(rawValue: String)
    var rawValue: String { get }
}

extension OpenEnum {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }
}

public enum SpieltagStatus: OpenEnum {
    case setup, open, active, completed
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "setup": self = .setup
        case "open": self = .open
        case "active": self = .active
        case "completed": self = .completed
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .setup: "setup"
        case .open: "open"
        case .active: "active"
        case .completed: "completed"
        case .unknown(let value): value
        }
    }
}

public enum Sport: OpenEnum {
    case padel
    case unknown(String)

    public init(rawValue: String) {
        self = rawValue == "padel" ? .padel : .unknown(rawValue)
    }

    public var rawValue: String {
        switch self {
        case .padel: "padel"
        case .unknown(let value): value
        }
    }

    /// Whether this SDK can record matches of this sport.
    public var isSupported: Bool { self == .padel }
}

public enum ResultFormat: OpenEnum {
    case setsGames
    case unknown(String)

    public init(rawValue: String) {
        self = rawValue == "sets_games" ? .setsGames : .unknown(rawValue)
    }

    public var rawValue: String {
        switch self {
        case .setsGames: "sets_games"
        case .unknown(let value): value
        }
    }

    public var isSupported: Bool { self == .setsGames }
}

/// Scoring of a round.
public enum RoundScoring: OpenEnum {
    /// A draw leaves the match open.
    case wins
    /// A draw is a final result.
    case points
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "wins": self = .wins
        case "points": self = .points
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .wins: "wins"
        case .points: "points"
        case .unknown(let value): value
        }
    }
}

/// Why a result is locked (423).
public enum LockReason: OpenEnum {
    case spieltagCompleted
    /// The preliminary round of a tournament is closed.
    case prelimClosed
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "spieltag_completed": self = .spieltagCompleted
        case "prelim_closed": self = .prelimClosed
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .spieltagCompleted: "spieltag_completed"
        case .prelimClosed: "prelim_closed"
        case .unknown(let value): value
        }
    }
}

// MARK: - Meta & group

public struct Meta: Hashable, Sendable, Codable {
    /// Feature names announced in `features`.
    public enum Feature {
        public static let result = "result"
        public static let details = "details"
    }

    public var apiVersion: Int
    /// `min_client.racketsports`: older apps show an update hint and do not write.
    public var minAppVersion: String
    public var features: Set<String>
    /// Protocol formats the server evaluates. Others are stored, not evaluated.
    public var detailFormatVersions: [Int]

    public init(apiVersion: Int = 1, minAppVersion: String, features: Set<String>, detailFormatVersions: [Int] = [1]) {
        self.apiVersion = apiVersion
        self.minAppVersion = minAppVersion
        self.features = features
        self.detailFormatVersions = detailFormatVersions
    }

    /// The app hides result recording when the server does not announce it.
    public var supportsResults: Bool { features.contains(Feature.result) }
    public var supportsDetails: Bool { features.contains(Feature.details) }
}

/// Result of comparing the app version with `Meta.minAppVersion`.
public enum Compatibility: Hashable, Sendable {
    case supported(Meta)
    case updateRequired(minimumVersion: String, Meta)

    public var meta: Meta {
        switch self {
        case .supported(let meta), .updateRequired(_, let meta): meta
        }
    }
}

public struct Group: Hashable, Sendable, Codable {
    /// Normalised group code, as returned by the server.
    public var code: String
    public var name: String
    public var sport: Sport
    public var resultFormat: ResultFormat

    public init(code: String, name: String, sport: Sport, resultFormat: ResultFormat) {
        self.code = code
        self.name = name
        self.sport = sport
        self.resultFormat = resultFormat
    }

    /// The app only offers recording for a sport and result format it can count.
    public var canRecord: Bool { sport.isSupported && resultFormat.isSupported }
}

// MARK: - Spieltage

/// A running Spieltag, as listed by `GET /spieltage`.
public struct Spieltag: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    /// ISO date (`yyyy-MM-dd`), local time of the venue (Europe/Zurich).
    public var date: String
    /// `HH:MM`
    public var startTime: String?
    public var location: String?
    public var status: SpieltagStatus
    public var sport: Sport
    public var resultFormat: ResultFormat
    public var numCourts: Int
    /// Number of rounds over all phases.
    public var roundCount: Int
    /// Tournament with preliminary and final round.
    public var isTournament: Bool
    /// For display only.
    public var countsForElo: Bool

    public init(
        id: String, date: String, startTime: String? = nil, location: String? = nil,
        status: SpieltagStatus = .active, sport: Sport = .padel, resultFormat: ResultFormat = .setsGames,
        numCourts: Int, roundCount: Int, isTournament: Bool = false, countsForElo: Bool = true
    ) {
        self.id = id
        self.date = date
        self.startTime = startTime
        self.location = location
        self.status = status
        self.sport = sport
        self.resultFormat = resultFormat
        self.numCourts = numCourts
        self.roundCount = roundCount
        self.isTournament = isTournament
        self.countsForElo = countsForElo
    }

    /// `date` parsed as a calendar day in the current time zone.
    public var day: Date? { ISODay.parse(date) }
}

/// The schedule of a Spieltag (`GET /spieltage/{id}`).
public struct SpieltagDetail: Hashable, Sendable, Codable, Identifiable {
    public var spieltag: Spieltag
    public var players: [Player]
    public var rounds: [Round]

    public init(spieltag: Spieltag, players: [Player], rounds: [Round]) {
        self.spieltag = spieltag
        self.players = players
        self.rounds = rounds
    }

    public var id: String { spieltag.id }

    /// All matches in schedule order.
    public var matches: [Match] { rounds.flatMap(\.matches) }

    public func match(id: Match.ID) -> Match? { matches.first { $0.id == id } }

    public func player(id: Player.ID) -> Player? { players.first { $0.id == id } }

    /// Finds the player matching a stored "who am I" id.
    public func player(knownPlayerId: String) -> Player? {
        players.first { $0.knownPlayerId == knownPlayerId }
    }
}

public struct Round: Hashable, Sendable, Codable, Identifiable {
    /// `1` = preliminary round or a normal Spieltag, `2` = final round.
    public var phase: Int
    /// Ascending; the final round continues the numbering.
    public var number: Int
    public var scoring: RoundScoring
    public var sittingOut: [Player]
    /// Only fully staffed matches.
    public var matches: [Match]

    public init(phase: Int = 1, number: Int, scoring: RoundScoring = .wins, sittingOut: [Player] = [], matches: [Match]) {
        self.phase = phase
        self.number = number
        self.scoring = scoring
        self.sittingOut = sittingOut
        self.matches = matches
    }

    public var id: Int { number }
    public var isFinalRound: Bool { phase == 2 }
}

// MARK: - Match

public enum Team: Int, Hashable, Sendable, Codable, CaseIterable {
    case team1 = 1
    case team2 = 2

    public var opponent: Team { self == .team1 ? .team2 : .team1 }
}

/// Position of a player in a match: team 1 / 2, player 1 / 2.
public enum PlayerSlot: String, Hashable, Sendable, Codable, CaseIterable {
    case t1p1, t1p2, t2p1, t2p2

    public var team: Team { self == .t1p1 || self == .t1p2 ? .team1 : .team2 }

    public var partner: PlayerSlot {
        switch self {
        case .t1p1: .t1p2
        case .t1p2: .t1p1
        case .t2p1: .t2p2
        case .t2p2: .t2p1
        }
    }
}

public struct Player: Hashable, Sendable, Codable, Identifiable {
    /// Spieltag player id; used in results and the detail protocol.
    public var id: String
    public var name: String
    /// Stable id across Spieltage; the anchor for "who am I".
    public var knownPlayerId: String?

    public init(id: String, name: String, knownPlayerId: String? = nil) {
        self.id = id
        self.name = name
        self.knownPlayerId = knownPlayerId
    }
}

public struct SetScore: Hashable, Sendable, Codable {
    public var team1: Int
    public var team2: Int

    public init(team1: Int, team2: Int) {
        self.team1 = team1
        self.team2 = team2
    }

    public subscript(team: Team) -> Int {
        get { team == .team1 ? team1 : team2 }
        set { if team == .team1 { team1 = newValue } else { team2 = newValue } }
    }

    /// Games range accepted by MatchMates.
    public static let gamesRange = 0...15
}

public struct Match: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    /// Number of the round the match belongs to.
    public var round: Int
    public var court: Int
    /// The players of team 1. The API sends ids; the SDK resolves them via the Spieltag's players.
    public var team1: [Player]
    public var team2: [Player]
    /// In set order, without 0:0 sets.
    public var sets: [SetScore]
    /// Score key such as `6:4|3:6`; empty = no result yet. Sent back unchanged with the result.
    public var base: String
    /// Computed by the server from the sets and the round's scoring. Never compute it yourself.
    public var isCompleted: Bool
    /// `false` = the result is locked; do not offer recording.
    public var editable: Bool
    /// A detail protocol already exists; warn before recording again.
    public var hasDetails: Bool

    public init(
        id: String, round: Int = 1, court: Int, team1: [Player], team2: [Player],
        sets: [SetScore] = [], base: String = "", isCompleted: Bool = false,
        editable: Bool = true, hasDetails: Bool = false
    ) {
        self.id = id
        self.round = round
        self.court = court
        self.team1 = team1
        self.team2 = team2
        self.sets = sets
        self.base = base
        self.isCompleted = isCompleted
        self.editable = editable
        self.hasDetails = hasDetails
    }

    public var players: [Player] { team1 + team2 }
    public var hasResult: Bool { !sets.isEmpty }

    public func player(in slot: PlayerSlot) -> Player? {
        let team = slot.team == .team1 ? team1 : team2
        let index = (slot == .t1p1 || slot == .t2p1) ? 0 : 1
        return team.indices.contains(index) ? team[index] : nil
    }

    public func slot(of playerID: Player.ID) -> PlayerSlot? {
        PlayerSlot.allCases.first { player(in: $0)?.id == playerID }
    }

    public func players(of team: Team) -> [Player] { team == .team1 ? team1 : team2 }

    /// Finds the player matching a stored "who am I" id.
    public func player(knownPlayerId: String) -> Player? {
        players.first { $0.knownPlayerId == knownPlayerId }
    }
}

enum ISODay {
    static func parse(_ string: String) -> Date? {
        let parts = string.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
