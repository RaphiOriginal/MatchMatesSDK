import SwiftUI
import MatchMatesSDK
import MatchMatesMock

struct ConnectView: View {
    @Environment(AppModel.self) private var model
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
                Text("The 8-character code from your MatchMates group. Spaces and dashes are ignored. It is stored in the Keychain and only sent to matchmates.ch.")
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
                    Button("Use demo code \(MockMatchMatesServer.demoGroupCode)") {
                        code = MockMatchMatesServer.demoGroupCode
                        connect()
                    }
                }
            }
        }
        .navigationTitle("Connect")
    }

    private func connect() {
        error = nil
        Task {
            do { try await model.connect(code: code) } catch { self.error = error.localizedDescription }
        }
    }
}
