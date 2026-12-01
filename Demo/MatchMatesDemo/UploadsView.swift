import SwiftUI
import MatchMatesSDK

struct UploadsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if let message = model.lastMessage {
                Section { Label(message, systemImage: "info.circle") }
            }

            if !model.attention.isEmpty {
                Section("Needs attention") {
                    ForEach(model.attention) { notice in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(notice.title).font(.headline)
                            Text(notice.message).font(.subheadline)
                            HStack {
                                if case .conflict(_, .some, _) = notice.kind {
                                    Button("Keep mine") { Task { await model.keepMine(notice) } }
                                        .buttonStyle(.borderedProminent)
                                    Button("Keep stored") { model.dismiss(notice) }
                                        .buttonStyle(.bordered)
                                } else {
                                    Button("OK") { model.dismiss(notice) }.buttonStyle(.bordered)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            Section {
                ForEach(model.pendingUploads) { item in
                    VStack(alignment: .leading) {
                        Text("\(item.kind) · \(model.groups.first { $0.id == item.groupID }?.name ?? "Removed group")")
                            .font(.subheadline)
                        Text(item.matchId).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text("\(item.attempts) attempts\(item.lastError.map { " · \($0)" } ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Waiting for network")
            } footer: {
                Text("Uploads are retried automatically when the network returns. Each upload carries an upload_id, so retries never create duplicates.")
            }
        }
        .overlay {
            if model.pendingUploads.isEmpty && model.attention.isEmpty && model.lastMessage == nil {
                ContentUnavailableView("All uploaded", systemImage: "checkmark.icloud")
            }
        }
        .navigationTitle("Uploads")
        .toolbar {
            Button("Retry now", systemImage: "arrow.clockwise") { Task { await model.flush() } }
                .disabled(model.isBusy)
        }
        .task { await model.refreshQueue() }
    }
}
