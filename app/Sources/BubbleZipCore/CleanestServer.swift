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

    /// nil while no server has a score: the fastest one is used until then.
    /// Among equals the current server stays, because a switch drops the VPN's
    /// connections; otherwise the quicker one wins.
    public static func pick(_ candidates: [Candidate], current: String?) -> String? {
        let usable = candidates.filter { !$0.isDown && $0.score != nil }
        guard let top = usable.compactMap(\.score).max() else { return nil }
        let best = usable.filter { $0.score == top }
        if let current, best.contains(where: { $0.id == current }) { return current }
        return best.min { ($0.latency ?? .max) < ($1.latency ?? .max) }?.id
    }
}
