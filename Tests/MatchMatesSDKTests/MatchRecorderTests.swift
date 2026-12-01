import Foundation
import Testing
@testable import MatchMatesSDK

@Suite("MatchRecorder")
struct MatchRecorderTests {
    let match = Match(
        id: "m1", round: 1, court: 1,
        team1: [Player(id: "a", name: "A"), Player(id: "b", name: "B")],
        team2: [Player(id: "c", name: "C"), Player(id: "d", name: "D")],
        base: "rev-1"
    )

    private func win(_ recorder: inout MatchRecorder, _ team: Team, _ count: Int) {
        for _ in 0..<count { recorder.pointWon(by: team) }
    }

    @Test func gameAndServeRotation() {
        var r = MatchRecorder(match: match)
        #expect(r.state.server == .t1p1)
        win(&r, .team1, 4)
        #expect(r.state.currentGames == SetScore(team1: 1, team2: 0))
        #expect(r.state.server == .t2p1)
        win(&r, .team2, 4)
        #expect(r.state.server == .t1p2)
        win(&r, .team1, 4)
        #expect(r.state.server == .t2p2)
        #expect(r.points.filter { $0.endsGame }.count == 3)
    }

    @Test func onlyFinishedGamesCount() {
        var r = MatchRecorder(match: match)
        // 4:3 in games
        for team: Team in [.team1, .team2, .team1, .team2, .team1, .team2, .team1] { win(&r, team, 4) }
        // 30:15 in the running game
        win(&r, .team1, 2); win(&r, .team2, 1)
        #expect(r.resultSets == [SetScore(team1: 4, team2: 3)])
        #expect(r.makeProtocol().points.count == 7 * 4 + 3)
    }

    @Test func goldenPointDecidesAtFirstDeuce() {
        var r = MatchRecorder(match: match, scoring: Scoring(deuce: .goldenPoint))
        win(&r, .team1, 3); win(&r, .team2, 3)
        r.pointWon(by: .team2)
        #expect(r.state.currentGames == SetScore(team1: 0, team2: 1))
        // The receiving team (2) had a break point at 40:40.
        #expect(r.points.last?.breakPoint == true)
        #expect(r.points.last?.endsGame == true)
    }

    @Test func advantageNeedsTwoPoints() {
        var r = MatchRecorder(match: match, scoring: Scoring(deuce: .advantage))
        win(&r, .team1, 3); win(&r, .team2, 3)
        r.pointWon(by: .team1)
        #expect(r.state.pointsDisplay(for: .team1) == "AD")
        #expect(r.state.currentGames == SetScore(team1: 0, team2: 0))
        r.pointWon(by: .team1)
        #expect(r.state.currentGames == SetScore(team1: 1, team2: 0))
    }

    @Test func starPointDecidesAtThirdDeuce() {
        var r = MatchRecorder(match: match, scoring: Scoring(deuce: .starPoint))
        win(&r, .team1, 3); win(&r, .team2, 3)   // deuce 1
        r.pointWon(by: .team1); r.pointWon(by: .team2) // deuce 2
        r.pointWon(by: .team1); r.pointWon(by: .team2) // deuce 3
        #expect(r.state.currentGames == SetScore(team1: 0, team2: 0))
        r.pointWon(by: .team2)
        #expect(r.state.currentGames == SetScore(team1: 0, team2: 1))
    }

    @Test func tiebreakAtSixAll() {
        var r = MatchRecorder(match: match, scoring: Scoring(tiebreakAt: 6, bestOf: 1))
        for _ in 0..<6 { win(&r, .team1, 4); win(&r, .team2, 4) }
        #expect(r.state.isTiebreak)
        win(&r, .team2, 7)
        #expect(r.state.isMatchOver)
        #expect(r.state.winner == .team2)
        #expect(r.resultSets == [SetScore(team1: 6, team2: 7)])
        #expect(r.points.suffix(7).allSatisfy { $0.tiebreak })
    }

    @Test func superTiebreakInsteadOfThirdSet() {
        var r = MatchRecorder(match: match, scoring: Scoring(bestOf: 3, finalSet: .superTiebreak))
        for _ in 0..<6 { win(&r, .team1, 4) }
        for _ in 0..<6 { win(&r, .team2, 4) }
        #expect(r.state.isSuperTiebreak)
        win(&r, .team1, 10)
        #expect(r.state.winner == .team1)
        #expect(r.resultSets == [SetScore(team1: 6, team2: 0), SetScore(team1: 0, team2: 6), SetScore(team1: 1, team2: 0)])
    }

    @Test func noTiebreakNeedsTwoGameLead() {
        var r = MatchRecorder(match: match, scoring: Scoring(tiebreakAt: nil, bestOf: 1))
        for _ in 0..<6 { win(&r, .team1, 4); win(&r, .team2, 4) }
        #expect(!r.state.isTiebreak)
        win(&r, .team1, 4)
        #expect(!r.state.isMatchOver)
        win(&r, .team1, 4)
        #expect(r.state.winner == .team1)
        #expect(r.resultSets == [SetScore(team1: 8, team2: 6)])
    }

    @Test func noZeroZeroSets() {
        var r = MatchRecorder(match: match, scoring: Scoring(bestOf: 3))
        for _ in 0..<6 { win(&r, .team1, 4) }
        #expect(r.resultSets == [SetScore(team1: 6, team2: 0)])
    }

    @Test func undoReplays() {
        var r = MatchRecorder(match: match)
        win(&r, .team1, 4)
        r.undo()
        #expect(r.state.currentGames == SetScore(team1: 0, team2: 0))
        #expect(r.state.pointsDisplay(for: .team1) == "40")
        #expect(r.state.server == .t1p1)
    }

    @Test func protocolEncodesSnakeCase() throws {
        var r = MatchRecorder(match: match)
        r.pointWon(by: .team1)
        let json = String(decoding: try JSONEncoder().encode(r.makeProtocol()), as: UTF8.self)
        #expect(!json.contains("format_version")) // sent next to the protocol, not inside
        #expect(json.contains("\"started_at\""))
        #expect(json.contains("\"won_by\":1"))
        #expect(json.contains("\"serving_team\":1"))
        #expect(json.contains("\"t1p1\":\"a\""))
    }
}
