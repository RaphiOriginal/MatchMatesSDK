import SwiftUI
import MatchMatesSDK

struct SpieltageListView: View {
    @Environment(AppModel.self) private var model
    @State private var spieltage: [Spieltag] = []
    @State private var error: String?
    @State private var showsGroups = false

    var body: some View {
        List {
            if let error {
                Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.red)
            }
            Section {
                ForEach(spieltage) { spieltag in
                    NavigationLink(value: spieltag) {
                        VStack(alignment: .leading) {
                            HStack {
                                Text(spieltag.title).font(.headline)
                                if spieltag.isTournament { Image(systemName: "trophy").foregroundStyle(.orange) }
                            }
                            Text(spieltag.subtitle).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Running Spieltage")
            } footer: {
                Text("Only running Spieltage are listed, newest first.")
            }
        }
        .overlay {
            if spieltage.isEmpty && error == nil {
                ContentUnavailableView("No running Spieltag", systemImage: "calendar.badge.clock")
            }
        }
        .navigationTitle(model.group?.name ?? "Spieltage")
        .navigationDestination(for: Spieltag.self) { SpieltagView(summary: $0) }
        .toolbar {
            Button("Groups", systemImage: "person.3") { showsGroups = true }
        }
        .sheet(isPresented: $showsGroups) { GroupsView() }
        .refreshable { await load() }
        .task(id: model.group?.id) { spieltage = []; await load() }
    }

    private func load() async {
        do {
            spieltage = try await model.client.activeSpieltage()
            error = nil
        } catch {
            model.report(error)
            self.error = error.localizedDescription
        }
    }
}

struct SpieltagView: View {
    @Environment(AppModel.self) private var model
    let summary: Spieltag
    @State private var detail: SpieltagDetail?
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let detail {
                let spieltag = detail.spieltag
                if !spieltag.sport.isSupported || !spieltag.resultFormat.isSupported {
                    Label("This app cannot count \(spieltag.sport.rawValue) / \(spieltag.resultFormat.rawValue).", systemImage: "exclamationmark.triangle")
                }
                ForEach(detail.rounds) { round in
                    Section {
                        ForEach(round.matches) { match in
                            NavigationLink(value: match) {
                                MatchRow(match: match)
                            }
                        }
                        if !round.sittingOut.isEmpty {
                            Text("Sitting out: \(round.sittingOut.map(\.name).formatted())")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text(round.title(isTournament: spieltag.isTournament))
                    }
                }
            }
        }
        .navigationTitle(summary.title)
        .navigationDestination(for: Match.self) { match in
            MatchView(match: match, onFinished: { Task { await load() } })
        }
        .overlay { if detail == nil && error == nil { ProgressView() } }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        do {
            detail = try await model.client.spieltag(id: summary.id)
            error = nil
        } catch {
            model.report(error)
            self.error = error.localizedDescription
        }
    }
}

struct MatchRow: View {
    @Environment(AppModel.self) private var model
    let match: Match

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Court \(match.court)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if !match.editable { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
                if match.isCompleted { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                if match.hasDetails { Image(systemName: "chart.bar.doc.horizontal").foregroundStyle(.blue) }
                if match.hasResult { Text(match.sets.formatted).font(.callout.monospacedDigit().bold()) }
            }
            Text(teamLine(match.team1)) + Text("  vs  ").foregroundStyle(.secondary) + Text(teamLine(match.team2))
        }
    }

    private func teamLine(_ team: [Player]) -> AttributedString {
        var result = AttributedString(team.map(\.name).joined(separator: " / "))
        if let me = model.meKnownPlayerId, team.contains(where: { $0.knownPlayerId == me }) {
            result.font = .body.bold()
        }
        return result
    }
}

extension Spieltag {
    var title: String { location ?? day?.formatted(date: .complete, time: .omitted) ?? date }

    var subtitle: String {
        let date = day?.formatted(date: .abbreviated, time: .omitted) ?? self.date
        let time = startTime.map { " \($0)" } ?? ""
        return "\(date)\(time) · \(roundCount) rounds · \(numCourts) courts"
    }
}

extension Round {
    func title(isTournament: Bool) -> String {
        guard isTournament else { return "Round \(number)" }
        let phase = isFinalRound ? "Final round" : "Preliminary round"
        let scoring = scoring == .points ? " · points" : ""
        return "Round \(number) · \(phase)\(scoring)"
    }
}
