import Foundation

/// A reference made from the sound itself: what an episode shares, at the same
/// place, with at least two of its four neighbours, strictly (6 s pieces at 0.6+),
/// over the first 7 and the last 4 minutes.
enum Truth {
    /// Ends moved in to where one second on the run's own line is alike at 0.75+.
    static func trim(_ sim: [Float], nb: Int, run: SkipDetector.Run, strict: Float = 0.75) -> (Int, Int) {
        let k = run.bFrom - run.aFrom
        func sec(_ i: Int) -> Float {
            var s: Float = 0, n: Float = 0
            for j in i..<(i + 4) where j + k >= 0 && j + k < nb && j * nb + j + k < sim.count { s += sim[j * nb + j + k]; n += 1 }
            return n > 0 ? s / n : 0
        }
        var a = run.aFrom, b = run.aTo
        while a < b - 8, sec(a) < strict { a += 1 }
        while b > a + 8, sec(b - 3) < strict { b -= 1 }
        return (a, b)
    }

    static func make(_ t: [Float], _ others: [[Float]]) -> [SkipSegment] {
        let r = SkipDetector.sampleRate
        let d = Double(t.count) / r
        var out: [SkipSegment] = []
        for (kind, from, to) in [(SkipSegment.Kind.opening, 0.0, min(420, d * 0.45)), (.ending, max(d - 240, d * 0.6), d)] {
            let a = PCM.features(t, from: from, to: to)
            var found: [[SkipSegment]] = []
            for o in others {
                let od = Double(o.count) / r
                let b = kind == .opening ? PCM.features(o, from: 0, to: min(420, od * 0.45))
                                         : PCM.features(o, from: max(od - 240, od * 0.6), to: od)
                let sim = SkipDetector.similarity(a, b)
                let runs = SkipDetector.longRuns(sim, na: a.count, nb: b.count, minRows: Int(40 / SkipDetector.frameStep))
                    .filter { $0.score >= 0.6 }
                found.append(runs.max { $0.length < $1.length }.map { run in
                    let (f, t) = trim(sim, nb: b.count, run: run)
                    return [SkipSegment(kind: kind, from: a.time(f) - SkipDetector.frameStep, to: a.time(t))]
                } ?? [])
            }
            let all = found.compactMap(\.first)
            guard let anchor = all.max(by: { $0.to - $0.from < $1.to - $1.from }) else { continue }
            let group = all.filter { min($0.to, anchor.to) - max($0.from, anchor.from) >= 0.5 * min($0.to - $0.from, anchor.to - anchor.from) }
            guard group.count >= 2 else { continue }
            func median(_ x: [Double]) -> Double { let s = x.sorted(); return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2 }
            out.append(SkipSegment(kind: kind, from: median(group.map(\.from)), to: median(group.map(\.to))))
        }
        return out
    }
}
