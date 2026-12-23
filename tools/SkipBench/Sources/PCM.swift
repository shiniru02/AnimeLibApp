import Foundation

/// Whole episodes' sound at 8 kHz, kept on disk (work/pcm), for offline studies.
enum PCM {
    static func url(_ work: URL, _ id: Int) -> URL { work.appendingPathComponent("pcm/\(id).f32") }

    static func load(_ work: URL, _ id: Int) -> [Float]? {
        guard let d = try? Data(contentsOf: url(work, id)) else { return nil }
        var out = [Float](repeating: 0, count: d.count / 4)
        _ = out.withUnsafeMutableBytes { d.copyBytes(to: $0) }
        return out
    }

    static func save(_ work: URL, _ id: Int, _ s: [Float]) {
        try? FileManager.default.createDirectory(at: work.appendingPathComponent("pcm"), withIntermediateDirectories: true)
        let d = s.withUnsafeBytes { Data($0) }
        try? d.write(to: url(work, id))
    }

    /// Features of [from, to) of an episode, made the way the app makes them for that clip.
    static func features(_ s: [Float], from: Double, to: Double) -> SkipDetector.Features {
        let r = SkipDetector.sampleRate
        let a = max(0, Int(from * r)), b = min(s.count, Int(to * r))
        return SkipDetector.makeFeatures(b > a ? Array(s[a..<b]) : [], start: from, fileLength: Double(s.count) / r)
    }
}
