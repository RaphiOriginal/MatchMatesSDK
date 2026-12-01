import SwiftUI
import MatchMatesSDK

/// Stand-in for the watch: counts points and hands the recorder back when done.
struct ScoringView: View {
    @State private var recorder: MatchRecorder
    var onClose: (MatchRecorder?) -> Void

    init(recorder: MatchRecorder, onClose: @escaping (MatchRecorder?) -> Void) {
        _recorder = State(initialValue: recorder)
        self.onClose = onClose
    }
    @State private var confirmFinish = false

    var body: some View {
        let state = recorder.state
        NavigationStack {
            VStack(spacing: 16) {
                setsHeader(state)
                HStack(spacing: 12) {
                    teamButton(.team1, state)
                    teamButton(.team2, state)
                }
                .frame(maxHeight: .infinity)
                if state.isMatchOver {
                    Label("Match over", systemImage: "flag.checkered").font(.headline)
                }
                Text("Result to send: \(recorder.resultSets.formatted)")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                Text("\(recorder.points.count) points recorded")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle(state.isSuperTiebreak ? "Super tie-break" : state.isTiebreak ? "Tie-break" : "Set \(state.setNumber)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Discard", role: .destructive) { onClose(nil) }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { recorder.undo() }
                        .disabled(recorder.points.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Finish") { confirmFinish = true }.disabled(recorder.points.isEmpty)
                }
            }
            .confirmationDialog("Finish match?", isPresented: $confirmFinish, titleVisibility: .visible) {
                Button("Upload \(recorder.resultSets.formatted)") { onClose(recorder) }
            } message: {
                Text("Only finished games count. The point protocol includes the running game.")
            }
        }
    }

    private func setsHeader(_ state: LiveScore) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16) {
            ForEach(Team.allCases, id: \.self) { team in
                GridRow {
                    Text(names(team)).lineLimit(1)
                    ForEach(Array(state.completedSets.enumerated()), id: \.offset) { _, set in
                        Text("\(set[team])").monospacedDigit()
                    }
                    Text("\(state.currentGames[team])").monospacedDigit().bold()
                }
            }
        }
        .font(.title3)
    }

    private func teamButton(_ team: Team, _ state: LiveScore) -> some View {
        Button {
            recorder.pointWon(by: team)
        } label: {
            VStack(spacing: 8) {
                Text(names(team)).font(.headline).multilineTextAlignment(.center)
                Text(state.pointsDisplay(for: team))
                    .font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit())
                if state.servingTeam == team {
                    Label(recorder.player(in: state.server)?.name ?? "", systemImage: "tennisball.fill")
                        .font(.caption)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(team == .team1 ? .blue : .teal)
        .disabled(state.isMatchOver)
    }

    private func names(_ team: Team) -> String {
        recorder.match.players(of: team).map(\.name).joined(separator: " / ")
    }
}
