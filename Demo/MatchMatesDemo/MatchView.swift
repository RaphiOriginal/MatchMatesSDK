import SwiftUI
import MatchMatesSDK

struct MatchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let match: Match
    var onFinished: () -> Void

    @State private var deuce: DeuceRule = .goldenPoint
    @State private var bestOf = 0
    @State private var superTiebreak = true
    @State private var firstServer: PlayerSlot = .t1p1
    @State private var session: ScoringSession?
    @State private var meID: String?

    var body: some View {
        Form {
            Section("Teams") {
                LabeledContent("Team 1", value: match.team1.map(\.name).joined(separator: " / "))
                LabeledContent("Team 2", value: match.team2.map(\.name).joined(separator: " / "))
                if match.hasResult { LabeledContent("Current result", value: match.sets.formatted) }
            }

            if !match.editable {
                Section {
                    Label("The result of this match is locked. Recording is not offered.", systemImage: "lock.fill")
                        .foregroundStyle(.secondary)
                }
            } else if model.compatibility?.meta.supportsResults == false || model.group?.canRecord == false {
                Section {
                    Label("MatchMates does not accept results from this app for this group.", systemImage: "nosign")
                        .foregroundStyle(.secondary)
                }
            }

            if match.hasDetails {
                Section {
                    Label("Somebody already recorded this match. A new protocol replaces the existing one.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Picker("Who am I?", selection: $meID) {
                    Text("Not playing").tag(String?.none)
                    ForEach(match.players.filter { $0.knownPlayerId != nil }) { Text($0.name).tag($0.knownPlayerId) }
                }
                .onChange(of: meID) { _, id in model.setMe(match.players.first { $0.knownPlayerId == id }) }
            } footer: {
                Text("Stored on this device only, per group.")
            }

            Section("Scoring") {
                Picker("Deuce", selection: $deuce) {
                    Text("Golden point").tag(DeuceRule.goldenPoint)
                    Text("Star point").tag(DeuceRule.starPoint)
                    Text("Advantage").tag(DeuceRule.advantage)
                }
                Picker("Format", selection: $bestOf) {
                    Text("Open (timed)").tag(0)
                    Text("1 set").tag(1)
                    Text("Best of 3").tag(3)
                }
                if bestOf == 3 { Toggle("Super tie-break instead of 3rd set", isOn: $superTiebreak) }
                Picker("First serve", selection: $firstServer) {
                    ForEach(PlayerSlot.allCases, id: \.self) { slot in
                        Text(match.player(in: slot)?.name ?? slot.rawValue).tag(slot)
                    }
                }
            }

            Section {
                Button("Start counting", systemImage: "play.fill") {
                    session = ScoringSession(recorder: MatchRecorder(
                        match: match,
                        scoring: Scoring(
                            deuce: deuce, tiebreakAt: 6,
                            bestOf: bestOf == 0 ? nil : bestOf,
                            finalSet: bestOf == 3 ? (superTiebreak ? .superTiebreak : .full) : nil
                        ),
                        firstServer: firstServer
                    ))
                }
                .font(.headline)
                .disabled(!canRecord)
            }
        }
        .navigationTitle("Round \(match.round) · Court \(match.court)")
        .onAppear { meID = model.meKnownPlayerId.flatMap { id in match.player(knownPlayerId: id)?.knownPlayerId } }
        .fullScreenCover(item: $session) { session in
            ScoringView(recorder: session.recorder) { finished in
                self.session = nil
                if let finished {
                    dismiss()
                    Task {
                        await model.submit(finished)
                        onFinished()
                    }
                }
            }
        }
    }
}

extension MatchView {
    private var canRecord: Bool {
        match.editable && model.compatibility?.meta.supportsResults != false && model.group?.canRecord != false
            && model.compatibility.map { if case .updateRequired = $0 { false } else { true } } != false
    }
}

struct ScoringSession: Identifiable {
    let id = UUID()
    let recorder: MatchRecorder
}
