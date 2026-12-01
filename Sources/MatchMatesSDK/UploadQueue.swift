import Foundation
import Network

/// A queued upload waiting for the network.
public struct PendingUpload: Hashable, Sendable, Codable, Identifiable {
    public enum Payload: Hashable, Sendable, Codable {
        case result(ResultSubmission)
        case details(DetailsSubmission)
    }

    public var payload: Payload
    /// The group the upload belongs to (its hashed id, never the code).
    /// `nil` for uploads queued before multi-group support: they go to the active group.
    public var groupID: Group.ID?
    public var attempts: Int = 0
    public var lastError: String?

    public var id: UUID {
        switch payload {
        case .result(let r): r.uploadId
        case .details(let d): d.uploadId
        }
    }

    public var matchId: Match.ID {
        switch payload {
        case .result(let r): r.matchId
        case .details(let d): d.matchId
        }
    }

    public var kind: String {
        switch payload {
        case .result: "Result"
        case .details: "Details"
        }
    }
}

/// What happened to an upload during `UploadQueue.flush()`.
public enum UploadOutcome: Sendable {
    case resultUploaded(ResultSubmission, ResultReceipt)
    case detailsUploaded(DetailsSubmission, DetailsReceipt)
    /// 409 `conflict`: the web has another result. Let the user choose; to keep
    /// the recorded result, re-enqueue `submission.rebased(on: current)` with `groupID`.
    case conflict(ResultSubmission, current: Match?, groupID: Group.ID?)
    /// 409 `lineup_changed`: the schedule changed; point the user to the web.
    case lineupChanged(ResultSubmission, current: Match?)
    /// 423: the result is locked (Spieltag completed or preliminary round closed).
    /// The details are uploaded anyway.
    case locked(ResultSubmission, reason: LockReason)
    /// A permanent failure (404, 413, 422, 426, group removed, …). The upload was dropped.
    case failed(PendingUpload, MatchMatesError)
}

/// Persistent FIFO queue for uploads. Survives app restarts; retries on network,
/// 5xx and 429 errors; `upload_id` makes retries idempotent on the server.
public actor UploadQueue {
    public private(set) var items: [PendingUpload] = []
    private let fileURL: URL?
    private var isFlushing = false
    private var monitor: NWPathMonitor?

    /// - Parameter fileURL: where to persist the queue; `nil` keeps it in memory only.
    public init(fileURL: URL? = UploadQueue.defaultFileURL) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([PendingUpload].self, from: data) {
            items = stored
        }
    }

    public static var defaultFileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return dir.appending(path: "MatchMatesSDK/upload-queue.json")
    }

    /// Queues a result for `group`, the group the match belongs to.
    public func enqueue(_ result: ResultSubmission, for group: Group) {
        enqueue(result, groupID: group.id)
    }

    /// Queues a result for the group with this id (`nil`: the active group at upload time).
    public func enqueue(_ result: ResultSubmission, groupID: Group.ID?) {
        append(PendingUpload(payload: .result(result), groupID: groupID))
    }

    /// Queues a point protocol for `group`, the group the match belongs to.
    public func enqueue(_ details: DetailsSubmission, for group: Group) {
        // One protocol per match: a newer one replaces a queued older one.
        items.removeAll {
            if case .details(let d) = $0.payload { return d.matchId == details.matchId }
            return false
        }
        append(PendingUpload(payload: .details(details), groupID: group.id))
    }

    public func remove(id: PendingUpload.ID) {
        items.removeAll { $0.id == id }
        persist()
    }

    public func removeAll() {
        items.removeAll()
        persist()
    }

    /// Drops every queued upload and deletes the queue file.
    public func wipe() {
        items.removeAll()
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    /// The queued uploads of one group.
    public func items(in group: Group) -> [PendingUpload] {
        items.filter { $0.groupID == group.id }
    }

    /// Drops the queued uploads of one group, e.g. before removing it.
    public func removeAll(in group: Group) {
        items.removeAll { $0.groupID == group.id }
        persist()
    }

    /// Uploads queued items in order. Stops at the first retryable error and keeps
    /// the rest for the next attempt.
    @discardableResult
    public func flush(using client: MatchMatesClient) async -> [UploadOutcome] {
        guard !isFlushing else { return [] }
        isFlushing = true
        defer { isFlushing = false }

        var outcomes: [UploadOutcome] = []
        var index = 0
        while index < items.count {
            let item = items[index]
            do {
                var group: Group?
                if let id = item.groupID {
                    guard let saved = client.savedGroup(id: id) else { throw MatchMatesError.unknownGroup }
                    group = saved
                }
                switch item.payload {
                case .result(let result):
                    let receipt = try await client.upload(result, to: group)
                    outcomes.append(.resultUploaded(result, receipt))
                case .details(let details):
                    let receipt = try await client.upload(details, to: group)
                    outcomes.append(.detailsUploaded(details, receipt))
                }
                items.removeAll { $0.id == item.id }
            } catch {
                let error = MatchMatesClient.map(error)
                if error.isRetryable {
                    if let i = items.firstIndex(where: { $0.id == item.id }) {
                        items[i].attempts += 1
                        items[i].lastError = error.localizedDescription
                    }
                    break
                }
                items.removeAll { $0.id == item.id }
                outcomes.append(Self.outcome(for: item, error: error))
            }
            persist()
            // `items` shrank if the item was removed; otherwise move on.
            if items.indices.contains(index), items[index].id == item.id { index += 1 }
        }
        persist()
        return outcomes
    }

    /// Flushes whenever the network becomes available, reporting outcomes.
    public func startAutoFlush(
        using client: MatchMatesClient,
        onOutcomes: @escaping @Sendable ([UploadOutcome]) async -> Void
    ) {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied, let self else { return }
            Task {
                let outcomes = await self.flush(using: client)
                if !outcomes.isEmpty { await onOutcomes(outcomes) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "ch.matchmates.sdk.path-monitor"))
        self.monitor = monitor
    }

    public func stopAutoFlush() {
        monitor?.cancel()
        monitor = nil
    }

    // MARK: Private

    private func append(_ item: PendingUpload) {
        guard !items.contains(where: { $0.id == item.id }) else { return }
        items.append(item)
        persist()
    }

    private static func outcome(for item: PendingUpload, error: MatchMatesError) -> UploadOutcome {
        if case .result(let result) = item.payload {
            switch error {
            case .conflict(let current, _): return .conflict(result, current: current, groupID: item.groupID)
            case .lineupChanged(let current, _): return .lineupChanged(result, current: current)
            case .locked(let reason, _): return .locked(result, reason: reason)
            default: break
            }
        }
        var failed = item
        failed.lastError = error.localizedDescription
        return .failed(failed, error)
    }

    private func persist() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // Persisting is best effort; the queue still works in memory.
        }
    }
}
