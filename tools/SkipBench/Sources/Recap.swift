import Foundation

/// Method 2: a recap is made of the previous episode's pictures (and sound),
/// a preview of the next one's. Pieces of a few seconds each, at any place.
enum Borrowed {
    struct Cluster { let from: Double; let to: Double; let covered: Double; let pieces: Int }

    /// Where `target` repeats bits of `ref`, joined into stretches.
    static func clusters(target: SkipDetector.Features, ref: SkipDetector.Features,
                         skipTarget: [ClosedRange<Double>], skipRef: [ClosedRange<Double>],
                         minPiece: Double = 2.0, threshold: Float = 0.7, gap: Double = 8) -> [Cluster] {
        let step = SkipDetector.frameStep
        let sim = SkipDetector.similarity(target, ref)
        let runs = SkipDetector.runs(sim, na: target.count, nb: ref.count, minRows: Int(minPiece / step), threshold: threshold)
        var covered = [Bool](repeating: false, count: target.count)
        var pieceStarts = Set<Int>()
        for r in runs {
            let tMid = (target.time(r.aFrom) + target.time(r.aTo)) / 2
            let rMid = (ref.time(r.bFrom) + ref.time(r.bTo)) / 2
            if skipTarget.contains(where: { $0.contains(tMid) }) || skipRef.contains(where: { $0.contains(rMid) }) { continue }
            for i in r.aFrom...r.aTo { covered[i] = true }
            pieceStarts.insert(r.aFrom)
        }
        var out: [Cluster] = []
        var i = 0
        let gapRows = Int(gap / step)
        while i < covered.count {
            guard covered[i] else { i += 1; continue }
            var last = i
            var count = 0
            var k = i
            while k < covered.count, k - last <= gapRows {
                if covered[k] { last = k; count += 1 }
                k += 1
            }
            let pieces = pieceStarts.filter { $0 >= i && $0 <= last }.count
            out.append(Cluster(from: target.time(i) - step, to: target.time(last), covered: Double(count) * step, pieces: pieces))
            i = last + 1
        }
        return out
    }

    /// The recap: right after the opening (or right before it).
    static func recap(_ cl: [Cluster], opening: SkipSegment?) -> SkipSegment? {
        let good = cl.filter { $0.covered >= 10 && $0.covered / ($0.to - $0.from) >= 0.35 }
        let pick: Cluster?
        if let op = opening {
            pick = good.filter { ($0.from >= op.to - 5 && $0.from <= op.to + 45) || ($0.to <= op.from + 5 && $0.to >= op.from - 45) }
                .max { $0.covered < $1.covered }
        } else {
            pick = good.filter { $0.from < 240 }.max { $0.covered < $1.covered }
        }
        return pick.map { SkipSegment(kind: .recap, from: $0.from, to: $0.to, source: "пред. серия") }
    }

    /// The preview: the last stretch near the end of the file.
    static func preview(_ cl: [Cluster], fileLength: Double) -> SkipSegment? {
        let good = cl.filter { $0.covered >= 6 && $0.covered / ($0.to - $0.from) >= 0.35 && fileLength - $0.to <= 60 }
        return good.max { $0.to < $1.to }.map { SkipSegment(kind: .outro, from: $0.from, to: $0.to, source: "след. серия") }
    }
}
