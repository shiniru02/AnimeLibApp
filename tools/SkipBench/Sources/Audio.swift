import AVFoundation
import Foundation

/// Reading sound the way the app does: Kodik's mp4, audio samples only.
enum Audio {
    static let headers = ["Referer": Prefs.site + "/", "User-Agent": Config.userAgent]

    struct Failure: LocalizedError { let errorDescription: String? }

    static func index(_ t: Translation) async throws -> Mp4Audio.Index {
        guard let s = await DownloadManager.source(t, quality: 360), let url = s.urls.first else {
            throw Failure(errorDescription: "Kodik не дал видео")
        }
        return try await Mp4Audio.index(url, headers: headers)
    }

    struct Clip {
        let start: Double
        let samples8: [Float]
        let samples16: [Float]
        let fetched: Int64
        let ranges: Int
        let seconds: Double
    }

    static func read(_ index: Mp4Audio.Index, from: Double, to: Double, limit: Int, want16: Bool) async throws -> Clip {
        let started = Date()
        let piece = try await Mp4Audio.piece(index, from: from, to: to, headers: headers, limit: limit)
        defer { try? FileManager.default.removeItem(at: piece.file) }
        let asset = AVURLAsset(url: piece.file)
        let r = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600),
                            duration: CMTime(seconds: to - from, preferredTimescale: 600))
        let s8 = try await SkipDetector.pcm(asset, range: r)
        let s16 = want16 ? try await pcm(asset, range: r, rate: 16000) : []
        return Clip(start: from, samples8: s8, samples16: s16, fetched: piece.fetched, ranges: piece.ranges,
                    seconds: Date().timeIntervalSince(started))
    }

    /// As SkipDetector.pcm, at any rate.
    static func pcm(_ asset: AVURLAsset, range: CMTimeRange, rate: Double) async throws -> [Float] {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure(errorDescription: "нет звука") }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw Failure(errorDescription: reader.error?.localizedDescription) }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / 4
            guard count > 0 else { continue }
            var chunk = [Float](repeating: 0, count: count)
            let st = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: $0.baseAddress!) }
            if st == noErr { samples.append(contentsOf: chunk) }
        }
        if reader.status == .failed { throw Failure(errorDescription: reader.error?.localizedDescription) }
        return samples
    }
}
