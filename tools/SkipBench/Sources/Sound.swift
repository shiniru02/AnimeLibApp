import AVFoundation
import Foundation
import SoundAnalysis

/// Apple's built-in sound classifier: music, singing, speech per second.
enum Sound {
    struct Row { let t: Double; let music: Double; let singing: Double; let speech: Double }

    final class Collector: NSObject, SNResultsObserving {
        var rows: [Row] = []
        let start: Double
        init(start: Double) { self.start = start }
        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let c = result as? SNClassificationResult else { return }
            func v(_ id: String) -> Double { c.classification(forIdentifier: id)?.confidence ?? 0 }
            let mid = c.timeRange.start.seconds + c.timeRange.duration.seconds / 2
            rows.append(Row(t: start + mid, music: v("music"), singing: v("singing"), speech: v("speech")))
        }
    }

    static func classify(_ samples: [Float], start: Double, rate: Double = 16000) throws -> [Row] {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let req = try SNClassifySoundRequest(classifierIdentifier: .version1)
        req.windowDuration = CMTime(seconds: 1.0, preferredTimescale: 1000)
        req.overlapFactor = 0.5
        let col = Collector(start: start)
        try analyzer.add(req, withObserver: col)
        let chunk = Int(rate)
        var pos = 0
        while pos < samples.count {
            let n = min(chunk, samples.count - pos)
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
            buf.frameLength = AVAudioFrameCount(n)
            samples.withUnsafeBufferPointer { sp in
                buf.floatChannelData![0].update(from: sp.baseAddress! + pos, count: n)
            }
            analyzer.analyze(buf, atAudioFramePosition: AVAudioFramePosition(pos))
            pos += n
        }
        analyzer.completeAnalysis()
        return col.rows.sorted { $0.t < $1.t }
    }

    /// Music or singing, smoothed over ±2 s.
    static func musicCurve(_ rows: [Row]) -> [(t: Double, m: Double, s: Double)] {
        rows.indices.map { i in
            let lo = max(0, i - 4), hi = min(rows.count - 1, i + 4)
            var m = 0.0, s = 0.0
            for j in lo...hi { m += max(rows[j].music, rows[j].singing); s += rows[j].singing }
            let n = Double(hi - lo + 1)
            return (rows[i].t, m / n, s / n)
        }
    }

    /// A song of a minute or more: the longest music with singing in it.
    static func longestSong(_ rows: [Row], minLength: Double = 50) -> (from: Double, to: Double)? {
        let c = musicCurve(rows)
        var best: (Double, Double)?
        var i = 0
        while i < c.count {
            guard c[i].m >= 0.5 else { i += 1; continue }
            var j = i
            var gapStart = -1
            var k = i
            while k < c.count {
                if c[k].m >= 0.5 { j = k; gapStart = -1 }
                else {
                    if gapStart < 0 { gapStart = k }
                    if c[k].t - c[gapStart].t > 3 { break }
                }
                k += 1
            }
            let from = c[i].t, to = c[j].t
            let sung = c[i...j].filter { $0.s >= 0.3 }.count
            if to - from >= minLength, Double(sung) / Double(j - i + 1) >= 0.2, (best == nil || to - from > best!.1 - best!.0) {
                best = (from, to)
            }
            i = j + 1
        }
        return best.map { (from: $0.0 - 0.25, to: $0.1 + 0.25) }
    }

    /// Moves a border found by comparing to where the music starts (or
    /// stops) nearby, if it does within `reach` seconds.
    static func snap(_ t: Double, rows: [Row], rising: Bool, reach: Double = 8) -> Double? {
        let c = musicCurve(rows)
        var best: Double?
        for i in 1..<max(1, c.count) {
            let up = c[i - 1].m < 0.5 && c[i].m >= 0.5
            let down = c[i - 1].m >= 0.5 && c[i].m < 0.5
            guard rising ? up : down else { continue }
            let at = (c[i - 1].t + c[i].t) / 2
            if abs(at - t) <= reach, best == nil || abs(at - t) < abs(best! - t) { best = at }
        }
        return best
    }
}
