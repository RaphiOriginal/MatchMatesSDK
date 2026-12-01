import Foundation
import Observation
import MatchMatesSDK
import MatchMatesMock

/// App-wide state: the SDK client, the upload queue and (in mock mode) the mock server.
@MainActor
@Observable
final class AppModel {
    enum Backend: String, CaseIterable, Identifiable {
        case mock = "Mock server"
        case production = "matchmates.ch"
        var id: String { rawValue }
    }

    private(set) var backend: Backend
    private(set) var client: MatchMatesClient
    let mockServer = MockMatchMatesServer()
    let queue = UploadQueue()

    var group: Group?
    var compatibility: Compatibility?
    var pendingUploads: [PendingUpload] = []
    /// Outcomes needing the user's attention (409, 423, failures).
    var attention: [UploadNotice] = []
    var lastMessage: String?
    var isBusy = false

    init() {
        let stored = UserDefaults.standard.string(forKey: "backend").flatMap(Backend.init(rawValue:)) ?? .mock
        backend = stored
        client = Self.makeClient(stored, mock: mockServer)
    }

    private static func makeClient(_ backend: Backend, mock: MockMatchMatesServer) -> MatchMatesClient {
        let configuration = MatchMatesConfiguration.fromMainBundle()
        switch backend {
        case .mock:
            return MatchMatesClient(
                configuration: configuration,
                groupCodeStore: KeychainGroupCodeStore(account: "group-code-mock"),
                transport: mock.transport
            )
        case .production:
            return MatchMatesClient(configuration: configuration)
        }
    }

    func switchBackend(_ backend: Backend) {
        guard backend != self.backend else { return }
        UserDefaults.standard.set(backend.rawValue, forKey: "backend")
        self.backend = backend
        client = Self.makeClient(backend, mock: mockServer)
        group = nil
        Task {
            await queue.stopAutoFlush()
            await start()
        }
    }

    // MARK: Lifecycle

    func start() async {
        await refreshQueue()
        do {
            compatibility = try await client.checkCompatibility()
        } catch {
            lastMessage = error.localizedDescription
        }
        if client.storedGroupCode != nil {
            do { group = try await client.group() } catch { report(error); lastMessage = error.localizedDescription }
        }
        await queue.startAutoFlush(using: client) { [weak self] outcomes in
            await self?.handle(outcomes)
        }
    }

    func connect(code: String) async throws {
        isBusy = true
        defer { isBusy = false }
        group = try await client.connect(groupCode: code)
    }

    func disconnect() {
        client.disconnect()
        group = nil
    }

    /// A wrong or deleted group code: the SDK has dropped it, so return to the connect screen.
    func report(_ error: any Error) {
        if case MatchMatesError.groupNotFound = error { group = nil }
    }

    // MARK: Who am I

    var meKnownPlayerId: String? {
        group.flatMap { client.knownPlayerId(for: $0) }
    }

    func setMe(_ player: Player?) {
        guard let group else { return }
        client.setMe(player, in: group)
    }

    // MARK: Uploads

    func submit(_ recorder: MatchRecorder) async {
        await queue.enqueue(recorder.makeResultSubmission())
        await queue.enqueue(recorder.makeDetailsSubmission())
        await flush()
    }

    func flush() async {
        isBusy = true
        let outcomes = await queue.flush(using: client)
        isBusy = false
        handle(outcomes)
        await refreshQueue()
    }

    func refreshQueue() async {
        pendingUploads = await queue.items
    }

    func keepMine(_ notice: UploadNotice) async {
        guard case .conflict(let submission, let current?) = notice.kind else { return }
        await queue.enqueue(submission.rebased(on: current))
        attention.removeAll { $0.id == notice.id }
        await flush()
    }

    func dismiss(_ notice: UploadNotice) {
        attention.removeAll { $0.id == notice.id }
    }

    private func handle(_ outcomes: [UploadOutcome]) {
        for outcome in outcomes {
            switch outcome {
            case .resultUploaded(_, let receipt):
                lastMessage = "Result uploaded: \(receipt.match.sets.formatted)\(receipt.replayed ? " (already stored)" : "")"
            case .detailsUploaded(_, let receipt):
                lastMessage = receipt.evaluated ? "Point protocol uploaded." : "Point protocol stored; MatchMates does not evaluate this format yet."
            case .conflict(let submission, let current):
                attention.append(UploadNotice(kind: .conflict(submission, current)))
            case .lineupChanged(let submission, let current):
                attention.append(UploadNotice(kind: .lineupChanged(submission, current)))
            case .locked(let submission, let reason):
                attention.append(UploadNotice(kind: .locked(submission, reason)))
            case .failed(let item, let error):
                report(error)
                attention.append(UploadNotice(kind: .failed(item, error.localizedDescription)))
            }
        }
        Task { await refreshQueue() }
    }
}

struct UploadNotice: Identifiable {
    enum Kind {
        case conflict(ResultSubmission, Match?)
        case lineupChanged(ResultSubmission, Match?)
        case locked(ResultSubmission, LockReason)
        case failed(PendingUpload, String)
    }

    let id = UUID()
    let kind: Kind

    var title: String {
        switch kind {
        case .conflict: "Another result was stored"
        case .lineupChanged: "Lineup changed"
        case .locked(_, .prelimClosed): "Preliminary round closed"
        case .locked: "Result locked"
        case .failed(let item, _): "\(item.kind) upload failed"
        }
    }

    var message: String {
        switch kind {
        case .conflict(let mine, let current):
            "Yours: \(mine.uploadedSets.formatted). Stored: \((current?.sets ?? []).formatted)."
        case .lineupChanged:
            "The lineup of this match changed. Please enter the result on matchmates.ch."
        case .locked:
            "MatchMates no longer accepts this result. The point protocol was uploaded anyway."
        case .failed(_, let message):
            message
        }
    }
}

extension [SetScore] {
    var formatted: String { isEmpty ? "–" : map { "\($0.team1):\($0.team2)" }.joined(separator: " ") }
}
