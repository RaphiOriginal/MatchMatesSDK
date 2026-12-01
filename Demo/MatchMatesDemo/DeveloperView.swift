import SwiftUI
import MatchMatesSDK
import MatchMatesMock

/// Switch backends and trigger the edge cases of the v1 contract on the mock server.
struct DeveloperView: View {
    @Environment(AppModel.self) private var model
    @State private var matchID = ""
    @State private var offline = false
    @State private var minVersion = "1.0.0"
    @State private var log: [MockMatchMatesServer.LogEntry] = []
    @State private var protocolJSON: String?
    @State private var confirmsWipe = false

    var body: some View {
        Form {
            Section("Backend") {
                Picker("Server", selection: Binding(get: { model.backend }, set: { model.switchBackend($0) })) {
                    ForEach(AppModel.Backend.allCases) { Text($0.rawValue).tag($0) }
                }
                LabeledContent("User-Agent", value: model.client.configuration.userAgent)
                if let meta = model.compatibility?.meta {
                    LabeledContent("API version", value: "\(meta.apiVersion)")
                    LabeledContent("Features", value: meta.features.sorted().formatted())
                    LabeledContent("Min. app version", value: meta.minAppVersion)
                }
                Button("Check compatibility") {
                    Task { model.compatibility = try? await model.client.checkCompatibility() }
                }
            }

            Section {
                Button("Wipe all data", systemImage: "trash", role: .destructive) { confirmsWipe = true }
            } footer: {
                Text("Deletes every group code in the Keychain, every \"who am I\" and all uploads not sent yet.")
            }

            if model.backend == .mock {
                let server = model.mockServer
                Section {
                    Toggle("Offline", isOn: $offline)
                        .onChange(of: offline) { _, value in
                            server.isOffline = value
                            if !value { Task { await model.flush() } }
                        }
                    HStack {
                        TextField("Min. app version", text: $minVersion)
                        Button("Set") {
                            server.minAppVersion = minVersion
                            Task { model.compatibility = try? await model.client.checkCompatibility() }
                        }
                    }
                    Button("Rate-limit next request (429)") { server.rateLimitNext() }
                    if let group = model.group {
                        Button("Delete \(group.name) on the web (→ 404 group_not_found)", role: .destructive) {
                            server.deleteGroup(code: group.code)
                        }
                    }
                } header: {
                    Text("Mock server")
                }

                Section {
                    Picker("Match", selection: $matchID) {
                        ForEach(server.matchRefs()) { Text($0.label).tag($0.id) }
                    }
                    Button("Another result is stored (→ 409 conflict)") { server.simulateWebResult(matchID: matchID) }
                    Button("Schedule recalculated (→ 409 lineup_changed)") { server.simulateLineupChange(matchID: matchID) }
                    Button("Show stored point protocol") { protocolJSON = server.storedDetailsJSON(matchID: matchID) ?? "No protocol stored." }
                } header: {
                    Text("Match scenarios")
                } footer: {
                    Text("Trigger a scenario after opening a match and before uploading.")
                }

                Section("Spieltag scenarios") {
                    Button("Complete the regular Spieltag (→ 423 spieltag_completed)") {
                        server.setStatus(.completed, spieltagID: MockMatchMatesServer.activeSpieltagID)
                    }
                    Button("Reopen the regular Spieltag") { server.setStatus(.active, spieltagID: MockMatchMatesServer.activeSpieltagID) }
                    Button("Close the tournament's preliminary round (→ 423 prelim_closed)") {
                        server.closePreliminaryRound(spieltagID: MockMatchMatesServer.tournamentSpieltagID)
                    }
                    Button("Reset mock data", role: .destructive) { server.reset() }
                }

                Section("Request log") {
                    ForEach(log) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(entry.status) \(entry.method) \(entry.path)").font(.caption.monospaced())
                            Text("\(entry.userAgent ?? "–") · code header: \(entry.sentGroupCode ? "yes" : "no")")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Button("Refresh log") { log = server.requestLog }
                }
            }
        }
        .navigationTitle("Developer")
        .confirmationDialog("Wipe all data?", isPresented: $confirmsWipe, titleVisibility: .visible) {
            Button("Wipe", role: .destructive) { Task { await model.wipeAllData() } }
        } message: {
            Text("Saved groups and unsent uploads cannot be restored.")
        }
        .onAppear {
            offline = model.mockServer.isOffline
            minVersion = model.mockServer.minAppVersion
            log = model.mockServer.requestLog
            if matchID.isEmpty { matchID = model.mockServer.matchRefs().first?.id ?? "" }
        }
        .sheet(item: Binding(get: { protocolJSON.map(JSONText.init) }, set: { protocolJSON = $0?.text })) { json in
            NavigationStack {
                ScrollView { Text(json.text).font(.caption.monospaced()).padding().textSelection(.enabled) }
                    .navigationTitle("Point protocol")
                    .toolbar { Button("Done") { protocolJSON = nil } }
            }
        }
    }
}

private struct JSONText: Identifiable {
    let text: String
    var id: String { text }
}
