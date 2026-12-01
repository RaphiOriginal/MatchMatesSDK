import SwiftUI
import MatchMatesSDK
import MatchMatesMock

struct ConnectView: View {
    @Environment(AppModel.self) private var model
    /// Called after a group was added (used when adding from the groups sheet).
    var onConnected: (() -> Void)? = nil
    @State private var code = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("Group code", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.title3.monospaced())
                    .submitLabel(.go)
                    .onSubmit(connect)
            } header: {
                Text("MatchMates group")
            } footer: {
                Text("The 8-character code from your MatchMates group. Spaces and dashes are ignored. It is stored in the Keychain and only sent to matchmates.ch. You can add several groups and switch between them.")
            }

            if let error {
                Section { Label(error, systemImage: "xmark.octagon").foregroundStyle(.red) }
            }

            Section {
                Button(action: connect) {
                    HStack {
                        Text("Connect")
                        if model.isBusy { Spacer(); ProgressView() }
                    }
                }
                .disabled(!MatchMatesClient.isValid(groupCode: code) || model.isBusy)
            }

            if model.backend == .mock {
                Section("Mock server") {
                    ForEach(MockMatchMatesServer.demoGroupCodes, id: \.self) { demo in
                        Button("Use demo code \(demo)") {
                            code = demo
                            connect()
                        }
                        .disabled(model.groups.contains { $0.code == demo })
                    }
                }
            }
        }
        .navigationTitle(model.groups.isEmpty ? "Connect" : "Add group")
    }

    private func connect() {
        error = nil
        Task {
            do {
                try await model.connect(code: code)
                onConnected?()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
