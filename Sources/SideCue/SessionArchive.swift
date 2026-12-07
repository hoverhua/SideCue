import Foundation

struct SessionArchive {
    let url: URL
    static let standard = SessionArchive(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SideCue/conversations.json"))

    struct Snapshot: Codable {
        var sessions: [Conversation] = []
        var nextPreparation = SessionPreparation()
        var pendingReviewDeletions: Set<UUID>?
    }

    func load() throws -> [Conversation] { try loadSnapshot().sessions }

    func loadSnapshot() throws -> Snapshot {
        guard FileManager.default.fileExists(atPath: url.path) else { return Snapshot() }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        var snapshot: Snapshot
        if let oldSessions = try? decoder.decode([Conversation].self, from: data) {
            snapshot = Snapshot(sessions: oldSessions)
        } else {
            snapshot = try decoder.decode(Snapshot.self, from: data)
        }
        for index in snapshot.sessions.indices {
            for cueIndex in snapshot.sessions[index].cues.indices where snapshot.sessions[index].cues[cueIndex].state == .generating {
                snapshot.sessions[index].cues[cueIndex].state = .interrupted
            }
        }
        return snapshot
    }

    func save(_ conversations: [Conversation], nextPreparation: SessionPreparation, pendingReviewDeletions: Set<UUID> = []) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(Snapshot(sessions: conversations.filter(\.hasContent), nextPreparation: nextPreparation,
                                                     pendingReviewDeletions: pendingReviewDeletions.isEmpty ? nil : pendingReviewDeletions))
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
