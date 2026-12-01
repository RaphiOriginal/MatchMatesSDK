import SwiftUI
import MatchMatesSDK

/// Saved groups: switch the active one, add another, remove one.
struct GroupsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pendingRemoval: MatchMatesSDK.Group?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.groups) { group in
                        Button {
                            model.activate(group)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(group.name).font(.headline)
                                    Text(caption(for: group)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if group.id == model.group?.id {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("Remove", systemImage: "trash", role: .destructive) { pendingRemoval = group }
                        }
                    }
                } header: {
                    Text("Saved groups")
                } footer: {
                    Text("Codes are kept in the Keychain of this device. Swipe to remove a group.")
                }

                Section {
                    NavigationLink {
                        ConnectView(onConnected: { dismiss() })
                    } label: {
                        Label("Add group", systemImage: "plus")
                    }
                }
            }
            .navigationTitle("Groups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog(
                "Remove \(pendingRemoval?.name ?? "group")?",
                isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                titleVisibility: .visible,
                presenting: pendingRemoval
            ) { group in
                Button("Remove", role: .destructive) {
                    Task {
                        await model.remove(group)
                        if model.groups.isEmpty { dismiss() }
                    }
                }
            } message: { group in
                let pending = model.pendingCount(in: group)
                Text(pending > 0
                     ? "\(pending) upload(s) of this group have not been sent yet and will be discarded."
                     : "You can add it again with its code.")
            }
        }
    }

    private func caption(for group: MatchMatesSDK.Group) -> String {
        let pending = model.pendingCount(in: group)
        return pending > 0 ? "\(pending) upload(s) waiting" : group.sport.rawValue.capitalized
    }
}
