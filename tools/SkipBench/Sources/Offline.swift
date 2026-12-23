import Foundation

/// Studies on sound already read (work/full): no traffic.
enum Offline {
    static func load(_ work: URL, _ id: Int, limit: Int) -> SkipDetector.Features? {
        SkipDetector.Features.load(work.appendingPathComponent("full/\(id)-L\(limit).bin"))
    }

    /// Long stretches (6 s and more, voice over allowed) that `a` shares with `b`.
    static func shared(_ a: SkipDetector.Features, _ b: SkipDetector.Features, minSeconds: Double = 6,
                       minScore: Float = 0.55) -> [(aFrom: Double, aTo: Double, bFrom: Double, score: Float)] {
        let sim = SkipDetector.similarity(a, b)
        return SkipDetector.longRuns(sim, na: a.count, nb: b.count, minRows: Int(minSeconds / SkipDetector.frameStep))
            .filter { $0.score >= minScore }
            .map { (a.time($0.aFrom) - SkipDetector.frameStep, a.time($0.aTo), b.time($0.bFrom) - SkipDetector.frameStep, $0.score) }
            .sorted { $0.aFrom < $1.aFrom }
    }

    static func dump(numbers: [String], ids: [String: Int], work: URL, limit: Int) {
        for (i, n) in numbers.enumerated() where i > 0 && i < numbers.count - 1 {
            guard let id = ids[n], let t = load(work, id, limit: limit),
                  let pid = ids[numbers[i - 1]], let p = load(work, pid, limit: limit),
                  let nid = ids[numbers[i + 1]], let x = load(work, nid, limit: limit) else { print("\(n): нет звука"); continue }
            let head = t.rows(0, Int(420 / SkipDetector.frameStep))
            let tail = t.rows(Int((t.fileLength - 240) / SkipDetector.frameStep), t.count)
            let f = { (l: [(aFrom: Double, aTo: Double, bFrom: Double, score: Float)]) in
                l.map { String(format: "%@–%@ ← %@ (%.2f)", Timecode.display($0.aFrom), Timecode.display($0.aTo), Timecode.display($0.bFrom), $0.score) }
                    .joined(separator: "; ")
            }
            print("\(n) [\(Timecode.display(t.fileLength))]")
            print("   начало ↔ пред.: \(f(shared(head, p)))")
            print("   конец ↔ след.:  \(f(shared(tail, x)))")
        }
    }
}
