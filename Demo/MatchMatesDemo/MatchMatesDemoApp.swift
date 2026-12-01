import SwiftUI

@main
struct MatchMatesDemoApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task { await model.start() }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            Tab("Matches", systemImage: "figure.racquetball") {
                NavigationStack {
                    if model.group == nil {
                        ConnectView()
                    } else {
                        SpieltageListView()
                    }
                }
            }
            Tab("Uploads", systemImage: "arrow.up.circle") {
                NavigationStack { UploadsView() }
            }
            .badge(model.pendingUploads.count + model.attention.count)
            Tab("Developer", systemImage: "hammer") {
                NavigationStack { DeveloperView() }
            }
        }
        .overlay(alignment: .top) { UpdateBanner() }
    }
}

struct UpdateBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .updateRequired(let minimum, _) = model.compatibility {
            Label("Update required: MatchMates needs version \(minimum) or later.", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold))
                .padding(10)
                .frame(maxWidth: .infinity)
                .background(.orange.gradient, in: .rect(cornerRadius: 12))
                .foregroundStyle(.white)
                .padding(.horizontal)
        }
    }
}
