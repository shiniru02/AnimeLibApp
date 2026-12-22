import Foundation

/// Debug: for every second of one clip, the best match anywhere in another.
enum Probe {
    static func timeline(_ a: SkipDetector.Features, _ b: SkipDetector.Features, from: Double, to: Double,
                         window: Double = 2, label: String) {
        let step = SkipDetector.frameStep
        let w = Int(window / step)
        let sim = SkipDetector.similarity(a, b)
        let na = a.count, nb = b.count
        print("== \(label)")
        var i = max(0, Int((from - a.start) / step))
        let end = min(na - w, Int((to - a.start) / step))
        while i < end {
            var best: Float = -1, at = 0
            for j in 0..<(nb - w) {
                var s: Float = 0
                for k in 0..<w { s += sim[(i + k) * nb + j + k] }
                if s > best { best = s; at = j }
            }
            let v = best / Float(w)
            let bar = String(repeating: "#", count: max(0, Int(v * 20)))
            print(String(format: "%@  %.2f  → %@  %@", Timecode.display(a.time(i)), v, Timecode.display(b.time(at)), bar))
            i += Int(1 / step)
        }
    }
}
