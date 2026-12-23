import Foundation

/// The automatic choice by IP score: the server with the highest score that answers.
public enum CleanestServer {
    public struct Candidate: Equatable, Sendable {
        public var id: String
        /// nil: not measured yet, or the lookups gave no score.
        public var score: Int?
        public var latency: Int?
        public var isDown: Bool

        public init(id: String, score: Int?, latency: Int? = nil, isDown: Bool = false) {
            self.id = id; self.score = score; self.latency = latency; self.isDown = isDown
        }
    }

    /// A switch drops the VPN's connections, so the current server stays until another one is
    /// better by this much: one lookup that did not answer already costs a few points.
    public static let margin = 10

    /// nil while no server has a score: the fastest one is used until then.
    /// Among equals the quicker one wins.
    public static func pick(_ candidates: [Candidate], current: String?) -> String? {
        let usable = candidates.filter { !$0.isDown && $0.score != nil }
        guard let top = usable.compactMap(\.score).max() else { return nil }
        if let now = usable.first(where: { $0.id == current }), let score = now.score, score > top - margin { return now.id }
        return usable.filter { $0.score == top }.min { ($0.latency ?? .max) < ($1.latency ?? .max) }?.id
    }
}
