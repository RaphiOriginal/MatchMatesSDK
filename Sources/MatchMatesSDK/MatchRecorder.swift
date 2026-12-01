import Foundation

/// Counts a padel doubles match point by point and produces both the result
/// (sets with finished games) and the format-1 detail protocol.
///
/// The state is derived by replaying the recorded points, so `undo()` is exact.
public struct MatchRecorder: Hashable, Sendable, Codable {
    public let match: Match
    public let scoring: Scoring
    /// Server order for regular games, e.g. `[t1p1, t2p1, t1p2, t2p2]`.
    public let serveOrder: [PlayerSlot]
    public let startedAt: Date
    public private(set) var points: [ProtocolPoint] = []
    public private(set) var state: LiveScore

    /// - Parameters:
    ///   - firstServer: who serves the first game.
    ///   - firstReceivingServer: who serves first for the other team (defaults to its player 1).
    public init(
        match: Match,
        scoring: Scoring = Scoring(),
        firstServer: PlayerSlot = .t1p1,
        firstReceivingServer: PlayerSlot? = nil,
        startedAt: Date = .now
    ) {
        let other = firstReceivingServer.flatMap { $0.team != firstServer.team ? $0 : nil }
            ?? (firstServer.team == .team1 ? .t2p1 : .t1p1)
        self.match = match
        self.scoring = scoring
        self.serveOrder = [firstServer, other, firstServer.partner, other.partner]
        self.startedAt = startedAt
        self.state = LiveScore(server: firstServer)
    }

    // MARK: Recording

    public mutating func pointWon(by team: Team, at date: Date = .now) {
        guard !state.isMatchOver else { return }
        let point = state.apply(winner: team, scoring: scoring, serveOrder: serveOrder,
                                t: max(0, date.timeIntervalSince(startedAt)))
        points.append(point)
    }

    public mutating func undo() {
        guard !points.isEmpty else { return }
        points.removeLast()
        var replay = LiveScore(server: serveOrder[0])
        for point in points {
            _ = replay.apply(winner: point.wonBy, scoring: scoring, serveOrder: serveOrder, t: point.t)
        }
        state = replay
    }

    // MARK: Output

    /// Sets with finished games only, without 0:0 sets. At 4:3 and 30:15 the
    /// current set reports 4:3.
    public var resultSets: [SetScore] {
        var sets = state.completedSets
        if !state.isSuperTiebreak { sets.append(state.currentGames) }
        return Array(sets.filter { $0.team1 + $0.team2 > 0 }.prefix(3))
    }

    /// The protocol including points of an unfinished game.
    public func makeProtocol() -> DetailProtocol {
        DetailProtocol(startedAt: startedAt, scoring: scoring, players: ProtocolPlayers(match: match), points: points)
    }

    public func player(in slot: PlayerSlot) -> Player? { match.player(in: slot) }
}

/// Current score of a running match.
public struct LiveScore: Hashable, Sendable, Codable {
    public private(set) var completedSets: [SetScore] = []
    public private(set) var currentGames = SetScore(team1: 0, team2: 0)
    /// Points in the current game or tie-break.
    public private(set) var currentPoints = SetScore(team1: 0, team2: 0)
    public private(set) var isTiebreak = false
    public private(set) var isSuperTiebreak = false
    public private(set) var server: PlayerSlot
    public private(set) var isMatchOver = false
    public private(set) var winner: Team?

    /// Index into the serve order for the next regular game.
    private var gameServerIndex = 0
    /// Points played in the running tie-break.
    private var tiebreakPointsPlayed = 0
    private var tiebreakStartIndex = 0

    init(server: PlayerSlot) { self.server = server }

    public var setNumber: Int { completedSets.count + 1 }
    public var servingTeam: Team { server.team }

    public var setsWon: SetScore {
        completedSets.reduce(into: SetScore(team1: 0, team2: 0)) { result, set in
            if set.team1 > set.team2 { result.team1 += 1 } else if set.team2 > set.team1 { result.team2 += 1 }
        }
    }

    /// Display value for a team's points in the running game ("0", "15", "30", "40", "AD").
    public func pointsDisplay(for team: Team) -> String {
        let own = currentPoints[team], other = currentPoints[team.opponent]
        if isTiebreak { return "\(own)" }
        if own >= 3 && other >= 3 {
            if own == other { return "40" }
            return own > other ? "AD" : "40"
        }
        return ["0", "15", "30", "40"][min(own, 3)]
    }

    // MARK: Rules

    mutating func apply(winner team: Team, scoring: Scoring, serveOrder: [PlayerSlot], t: Double) -> ProtocolPoint {
        let receiving = server.team.opponent
        let breakPoint = !isTiebreak && wouldWinGame(receiving, scoring: scoring)
        let point = ProtocolPoint(
            t: t, wonBy: team, servingTeam: server.team, server: server,
            breakPoint: breakPoint, tiebreak: isTiebreak, endsGame: false, set: setNumber
        )

        currentPoints[team] += 1
        var endsGame = false

        if isTiebreak {
            tiebreakPointsPlayed += 1
            let target = isSuperTiebreak ? 10 : 7
            let own = currentPoints[team], other = currentPoints[team.opponent]
            if own >= target && own - other >= 2 {
                endsGame = true
                finishTiebreak(winner: team, scoring: scoring, serveOrder: serveOrder)
            } else {
                // Server changes after the first point, then every two points.
                let changes = (tiebreakPointsPlayed + 1) / 2
                server = serveOrder[(tiebreakStartIndex + changes) % serveOrder.count]
            }
        } else if gameWon(by: team, scoring: scoring) {
            endsGame = true
            finishGame(winner: team, scoring: scoring, serveOrder: serveOrder)
        }

        var recorded = point
        recorded.endsGame = endsGame
        return recorded
    }

    private func wouldWinGame(_ team: Team, scoring: Scoring) -> Bool {
        var copy = currentPoints
        copy[team] += 1
        return Self.isGameWon(points: copy, by: team, before: currentPoints, scoring: scoring)
    }

    private func gameWon(by team: Team, scoring: Scoring) -> Bool {
        var before = currentPoints
        before[team] -= 1
        return Self.isGameWon(points: currentPoints, by: team, before: before, scoring: scoring)
    }

    private static func isGameWon(points: SetScore, by team: Team, before: SetScore, scoring: Scoring) -> Bool {
        let own = points[team], other = points[team.opponent]
        guard own >= 4 else { return false }
        if own - other >= 2 { return true }
        // Was the score level at 40:40 or later before this point?
        guard before.team1 == before.team2, before.team1 >= 3 else { return false }
        let deuceNumber = before.team1 - 2 // 3:3 = first deuce
        switch scoring.deuce {
        case .goldenPoint: return true
        case .starPoint: return deuceNumber >= 3
        case .advantage, .unknown: return false
        }
    }

    private mutating func finishGame(winner team: Team, scoring: Scoring, serveOrder: [PlayerSlot]) {
        currentGames[team] += 1
        currentPoints = SetScore(team1: 0, team2: 0)
        gameServerIndex = (gameServerIndex + 1) % serveOrder.count

        let own = currentGames[team], other = currentGames[team.opponent]
        if let tiebreakAt = scoring.tiebreakAt {
            if own >= tiebreakAt && own - other >= 2 || own > tiebreakAt {
                finishSet(winner: team, scoring: scoring, serveOrder: serveOrder)
            } else if own == tiebreakAt && other == tiebreakAt {
                startTiebreak(superTiebreak: false)
            }
        } else if own >= 6 && own - other >= 2 || own >= SetScore.gamesRange.upperBound {
            // No tie-break: the set needs a two-game lead (capped at MatchMates' 15 games).
            finishSet(winner: team, scoring: scoring, serveOrder: serveOrder)
        }
        server = isTiebreak ? serveOrder[tiebreakStartIndex] : serveOrder[gameServerIndex]
    }

    private mutating func finishTiebreak(winner team: Team, scoring: Scoring, serveOrder: [PlayerSlot]) {
        currentPoints = SetScore(team1: 0, team2: 0)
        isTiebreak = false
        // The tie-break counts as one game in the serve rotation.
        gameServerIndex = (tiebreakStartIndex + 1) % serveOrder.count
        if isSuperTiebreak {
            currentGames = team == .team1 ? SetScore(team1: 1, team2: 0) : SetScore(team1: 0, team2: 1)
            isSuperTiebreak = false
        } else {
            currentGames[team] += 1
        }
        finishSet(winner: team, scoring: scoring, serveOrder: serveOrder)
        server = serveOrder[gameServerIndex]
    }

    private mutating func finishSet(winner team: Team, scoring: Scoring, serveOrder: [PlayerSlot]) {
        completedSets.append(currentGames)
        currentGames = SetScore(team1: 0, team2: 0)

        let won = setsWon
        if let bestOf = scoring.bestOf {
            let needed = bestOf / 2 + 1
            if won[team] >= needed {
                isMatchOver = true
                winner = team
                return
            }
            let isDecidingSet = won.team1 == needed - 1 && won.team2 == needed - 1
            if isDecidingSet, scoring.finalSet == .superTiebreak {
                startTiebreak(superTiebreak: true)
            }
        }
        if completedSets.count >= 3 { // MatchMates stores at most 3 sets.
            isMatchOver = true
            winner = won.team1 == won.team2 ? nil : (won.team1 > won.team2 ? .team1 : .team2)
        }
    }

    private mutating func startTiebreak(superTiebreak: Bool) {
        isTiebreak = true
        isSuperTiebreak = superTiebreak
        tiebreakPointsPlayed = 0
        tiebreakStartIndex = gameServerIndex
    }
}
