import AVFoundation
import SwiftUI
import UIKit

private let thumbCache: NSCache<NSNumber, UIImage> = {
    let c = NSCache<NSNumber, UIImage>()
    c.countLimit = 300
    return c
}()

/// The site has no pictures for episodes, so a frame is taken from the
/// episode's own video (the smallest file of the AnimeLib player) and kept
/// on the phone. Episodes that only Kodik has get the title's cover instead.
actor EpisodeThumbnails {
    static let shared = EpisodeThumbnails()

    private let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private var durations: [String: Double] = UserDefaults.standard.dictionary(forKey: "episodeDurations") as? [String: Double] ?? [:]
    private var noVideo: Set<Int> = []
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let slots = 2
    private var paused = false
    private var pauseWaiters: [CheckedContinuation<Void, Never>] = []
    private var prefetching: [Int: Task<UIImage?, Never>] = [:]

    func setPaused(_ value: Bool) {
        paused = value
        if !value {
            let waiters = pauseWaiters
            pauseWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
    }

    nonisolated func cached(_ id: Int) -> UIImage? { thumbCache.object(forKey: id as NSNumber) }

    func duration(_ id: Int) -> Double? { durations[String(id)] }

    /// The episode's length from its AnimeLib video, without taking a frame:
    /// for an episode whose frame was kept from before lengths were.
    func length(for id: Int) async -> Double? {
        if let d = durations[String(id)] { return d }
        if noVideo.contains(id) { return nil }
        do {
            let asset: AVURLAsset
            let saved = DownloadManager.folder().appendingPathComponent("\(id).mp4")
            if FileManager.default.fileExists(atPath: saved.path) {
                asset = AVURLAsset(url: saved)
            } else {
                let r = try await API.shared.episode(id)
                guard let t = r.translations.filter(\.isNative).min(by: { $0.bestQuality < $1.bestQuality }),
                      let q = t.qualities.last, let url = await API.shared.videoURLs(t, q).first else { return nil }
                let headers = ["Referer": Prefs.site + "/", "User-Agent": Config.userAgent]
                asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            }
            let length = try await asset.load(.duration).seconds
            guard length.isFinite, length > 0 else { return nil }
            durations[String(id)] = length
            UserDefaults.standard.set(durations, forKey: "episodeDurations")
            return length
        } catch {
            log("Длина серии \(id): \(error.localizedDescription)")
            return nil
        }
    }

    /// A frame of the episode, or nil when it has no AnimeLib video.
    func image(for id: Int) async -> UIImage? {
        if let img = cached(id) { return img }
        if noVideo.contains(id) { return nil }
        // Already on its way from the title page's head start.
        if let early = prefetching[id] { return await early.value }
        return await load(id)
    }

    private func load(_ id: Int) async -> UIImage? {
        if let img = cached(id) { return img }
        let file = folder.appendingPathComponent("\(id).jpg")
        if let img = UIImage(contentsOfFile: file.path) {
            thumbCache.setObject(img, forKey: id as NSNumber)
            return img
        }

        await acquire()
        defer { release() }
        if Task.isCancelled { return nil }
        if let img = UIImage(contentsOfFile: file.path) { return img }

        do {
            let asset: AVURLAsset
            // A downloaded episode gives its frame from the phone, also offline.
            let saved = DownloadManager.folder().appendingPathComponent("\(id).mp4")
            if FileManager.default.fileExists(atPath: saved.path) {
                asset = AVURLAsset(url: saved)
            } else {
                let r = try await API.shared.episode(id)
                guard let t = r.translations.filter(\.isNative).min(by: { $0.bestQuality < $1.bestQuality }),
                      let q = t.qualities.last else {
                    noVideo.insert(id)
                    return nil
                }
                if Task.isCancelled { return nil }
                // The server that answers fastest, with fallback to others.
                let urls = await API.shared.videoURLs(t, q)
                let preferred = await VideoWarmup.shared.preferred(urls)
                let ordered = preferred.map { p in [p] + urls.filter { $0 != p } } ?? urls
                guard let first = ordered.first else { return nil }
                let headers = ["Referer": Prefs.site + "/", "User-Agent": Config.userAgent]
                asset = AVURLAsset(url: first, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            }
            let length = try await asset.load(.duration).seconds
            if length.isFinite, length > 0 {
                durations[String(id)] = length
                UserDefaults.standard.set(durations, forKey: "episodeDurations")
            }
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 512, height: 288)
            // A wide window lets it take the nearest keyframe as is, without
            // downloading and decoding the frames that follow it.
            gen.requestedTimeToleranceBefore = CMTime(seconds: 40, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 40, preferredTimescale: 600)
            // A quarter in: past the opening, before the ending.
            let at = length.isFinite && length > 0 ? length * 0.25 : 300
            let (cg, _) = try await gen.image(at: CMTime(seconds: at, preferredTimescale: 600))
            let img = UIImage(cgImage: cg)
            if let jpg = img.jpegData(compressionQuality: 0.8) { try? jpg.write(to: file) }
            thumbCache.setObject(img, forKey: id as NSNumber)
            return img
        } catch {
            if !Task.isCancelled { log("Кадр серии \(id): \(error.localizedDescription)") }
            return nil
        }
    }

    /// Starts the frames of the first episodes as soon as a title page has
    /// its list, before the rows ask: by the time they show, most are ready.
    /// Rows on screen still go first (the newest request is served first).
    func prefetch(_ ids: [Int]) {
        for id in ids where cached(id) == nil && prefetching[id] == nil && !noVideo.contains(id) {
            prefetching[id] = Task(priority: .utility) {
                let img = await self.load(id)
                self.donePrefetch(id)
                return img
            }
        }
    }

    private func donePrefetch(_ id: Int) { prefetching[id] = nil }

    // A few at a time, so a long list doesn't flood the site. The newest
    // request goes first: that is the row on screen now, while older ones
    // have usually scrolled away (and give up as soon as they get a turn).
    private func acquire() async {
        while paused {
            await withCheckedContinuation { pauseWaiters.append($0) }
        }
        if active < slots { active += 1; return }
        await withCheckedContinuation { waiting.append($0) }
        while paused {
            await withCheckedContinuation { pauseWaiters.append($0) }
        }
    }

    private func release() {
        if waiting.isEmpty { active -= 1 } else { waiting.removeLast().resume() }
    }
}

/// An episode's frame, or the title's cover while there is none.
struct EpisodeThumb: View {
    let episodeId: Int
    let fallback: URL?
    var duration: Binding<Double?>? = nil
    @State private var image: UIImage?
    @State private var noFrame = false

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemFill)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else if let fallback {
                // The title's cover right away while the frame is on its way
                // (and for good when the episode has none).
                RemoteImage(url: fallback)
                    .opacity(noFrame ? 1 : 0.55)
            } else {
                Image(systemName: "play.rectangle")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            }
        }
        .clipped()
        .task(id: episodeId) {
            if let c = EpisodeThumbnails.shared.cached(episodeId) {
                image = c
            } else {
                // Skip rows that only fly past while scrolling.
                try? await Task.sleep(nanoseconds: 60_000_000)
                if Task.isCancelled { return }
                let img = await EpisodeThumbnails.shared.image(for: episodeId)
                if Task.isCancelled { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    image = img
                    noFrame = img == nil
                }
            }
            if let duration { duration.wrappedValue = await EpisodeThumbnails.shared.duration(episodeId) }
        }
    }
}
