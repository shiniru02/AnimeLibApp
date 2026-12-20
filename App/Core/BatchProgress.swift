import Foundation

/// How far a whole queue of downloads has come, in bytes of all its episodes
/// together.
struct BatchProgress {
    struct Part {
        let id: Int
        var received: Int64 = 0
        /// 0: the server hasn't told the size yet.
        var total: Int64 = 0
        var quality = 0
        var isDone = false
    }

    /// The last share shown, and the episodes it was counted over.
    private var shown: (ids: Set<Int>, fraction: Double) = ([], 0)

    /// Bytes here and bytes in all; an episode of unknown size counts as the
    /// average of the known ones, or as one of its quality usually is.
    static func bytes(_ parts: [Part]) -> (done: Int64, total: Int64) {
        let known = parts.map(\.total).filter { $0 > 0 }
        let average = known.isEmpty ? nil : known.reduce(0, +) / Int64(known.count)
        return parts.reduce((0, 0)) { sum, p in
            let total = p.total > 0 ? p.total : max(average ?? usual(p.quality), p.received)
            return (sum.0 + (p.isDone ? total : min(p.received, total)), sum.1 + total)
        }
    }

    /// About this much for 24 minutes.
    static func usual(_ quality: Int) -> Int64 {
        switch quality {
        case 480: 140_000_000
        case 720: 230_000_000
        default: 400_000_000
        }
    }

    /// 0…1, whole only when every episode is here. It doesn't go back as a size
    /// turns out bigger or a file starts again, only when episodes are added.
    mutating func fraction(_ parts: [Part]) -> Double {
        guard !parts.isEmpty else { return 0 }
        if parts.allSatisfy(\.isDone) { return 1 }
        let (done, total) = Self.bytes(parts)
        var now = min(Double(done) / Double(max(total, 1)), 0.99)
        let ids = Set(parts.map(\.id))
        if ids.isSubset(of: shown.ids) { now = max(now, min(shown.fraction, 0.99)) }
        shown = (ids, now)
        return now
    }
}
