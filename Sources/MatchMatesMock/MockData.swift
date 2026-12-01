import Foundation
internal import MatchMatesAPI

enum MockData {
    typealias S = Components.Schemas

    /// Deterministic UUID strings: kind 1 = player, 2 = Spieltag, 3 = match.
    static func uuid(_ kind: Int, _ number: Int) -> String {
        String(format: "%08x-0000-4000-8000-%012x", kind, number)
    }

    static let players: [S.Player] = [
        ("Ari", "kp-ari"), ("Raphi", "kp-raphi"), ("Lena", "kp-lena"), ("Marco", "kp-marco"),
        ("Nina", "kp-nina"), ("Jonas", "kp-jonas"), ("Sara", "kp-sara"), ("Tim", "kp-tim"), ("Eva", nil),
    ].enumerated().map { index, entry in
        S.Player(id: uuid(1, index + 1), knownPlayerId: entry.1, name: entry.0)
    }

    /// A substitute that is not part of any schedule (used for lineup changes).
    static let substitute = S.Player(id: uuid(1, 99), knownPlayerId: "kp-sam", name: "Sam")

    /// Player indices per round: two courts with four players, the rest sits out.
    static let schedule: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8],
        [0, 2, 4, 8, 1, 3, 5, 6, 7],
        [0, 5, 7, 8, 1, 2, 4, 6, 3],
        [1, 7, 3, 8, 0, 6, 2, 5, 4],
    ]

    static let activeSpieltagID = uuid(2, 1)
    static let tournamentSpieltagID = uuid(2, 2)
    static let completedSpieltagID = uuid(2, 3)
    static let secondGroupSpieltagID = uuid(2, 4)

    static func spieltage() -> [S.SpieltagDetail] {
        let today = isoDay(.now)
        let lastWeek = isoDay(.now.addingTimeInterval(-7 * 86_400))
        return [
            detail(number: 1, date: today, startTime: "19:00", location: "Padelhalle Zürich",
                   status: "active", rounds: [(1, "wins"), (1, "wins"), (1, "wins"), (1, "wins")]),
            detail(number: 2, date: today, startTime: "10:00", location: "Turnier Halle 2",
                   status: "active", rounds: [(1, "points"), (1, "points"), (2, "wins")], tournament: true),
            detail(number: 3, date: lastWeek, startTime: "19:00", location: "Padelhalle Zürich",
                   status: "completed", rounds: [(1, "wins"), (1, "wins")], withResults: true),
        ]
    }

    /// The schedule of the second demo group.
    static func secondGroupSpieltage() -> [S.SpieltagDetail] {
        [detail(number: 4, date: isoDay(.now), startTime: "18:30", location: "Padel Arena Bern",
                status: "active", rounds: [(1, "wins"), (1, "wins"), (1, "wins")])]
    }

    private static func detail(
        number: Int, date: String, startTime: String?, location: String?, status: String,
        rounds: [(phase: Int, scoring: String)], tournament: Bool = false, withResults: Bool = false
    ) -> S.SpieltagDetail {
        let roundList = rounds.enumerated().map { index, round in
            let order = schedule[index % schedule.count]
            let matches = (0..<2).map { court in
                let p = order[(court * 4)..<(court * 4 + 4)].map { players[$0].id }
                let sets: [S.Set] = withResults ? [.init(team1Games: 6, team2Games: 3 + court)] : []
                return S.Match(
                    id: uuid(3, number * 100 + (index + 1) * 10 + court + 1),
                    court: court + 1, team1: [p[0], p[1]], team2: [p[2], p[3]],
                    sets: sets, base: baseKey(sets), isCompleted: withResults,
                    editable: status != "completed", hasDetails: false
                )
            }
            return S.Round(
                phase: round.phase, number: index + 1, scoring: round.scoring,
                sittingOut: order[8...].map { players[$0].id }, matches: matches
            )
        }
        return S.SpieltagDetail(
            spieltag: S.Spieltag(
                id: uuid(2, number), date: date, startTime: startTime, location: location, status: status,
                sport: "padel", resultFormat: "sets_games", numCourts: 2, roundCount: roundList.count,
                isTournament: tournament, countsForElo: !tournament
            ),
            players: players,
            rounds: roundList
        )
    }

    /// `6:4|3:6`; empty = no result yet.
    static func baseKey(_ sets: [S.Set]) -> String {
        sets.map { "\($0.team1Games):\($0.team2Games)" }.joined(separator: "|")
    }

    private static func isoDay(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Zurich") ?? .current
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}
