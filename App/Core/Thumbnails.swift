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

    /// Kept in Application Support, not Caches: iOS empties Caches when the
    /// phone is short of space, and every frame then had to be made again.
    /// A frame is about 35 KB; past `limit` the longest unseen ones go.
    private var folder: URL { Self.folder }
    nonisolated static let folder: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("thumbs", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Frames made before move over once.
        let old = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("thumbs")
        if let files = try? fm.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) {
            for f in files { try? fm.moveItem(at: f, to: dir.appendingPathComponent(f.lastPathComponent)) }
            try? fm.removeItem(at: old)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var d = dir
        try? d.setResourceValues(values)
        return dir
    }()
    nonisolated static let limit = 150 * 1024 * 1024

    /// Space the frames take, and how many there are: shown with the cache.
    nonisolated static func usage() -> (bytes: Int64, count: Int) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let bytes = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return (bytes, files.count)
    }

    /// «Очистить кэш»: the frames go too and are made again when needed.
    func clearAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        files.forEach { try? FileManager.default.removeItem(at: $0) }
        thumbCache.removeAllObjects()
        noVideo.removeAll()
        failed.removeAll()
        log("Кадры серий удалены: \(files.count)")
    }
    private var savedSinceTrim = 0
    private var durations: [String: Double] = UserDefaults.standard.dictionary(forKey: "episodeDurations") as? [String: Double] ?? [:]
    private var noVideo: Set<Int> = []
    /// Episodes no server gave a frame of: not asked for again for a while.
    private var failed: [Int: Date] = [:]
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let slots = 3
    private var paused = false
    private var pauseWaiters: [CheckedContinuation<Void, Never>] = []
    /// Frames made ahead of the rows, one at a time in list order: two
    /// slots stay free for the rows on screen.
    private var ahead: [Int] = []
    private var aheadRunner: Task<Void, Never>?
    private var aheadNow: (id: Int, task: Task<UIImage?, Never>)?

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
            } else if let cached = await SmartCache.shared.wholeFile(id) {
                asset = AVURLAsset(url: cached)
            } else {
                let r = try await SitePriority.background { try await API.shared.episode(id) }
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
        // Being made ahead right now; otherwise it is made at once, not after
        // the ones ahead of it in the list.
        if let now = aheadNow, now.id == id { return await now.task.value }
        ahead.removeAll { $0 == id }
        return await load(id)
    }

    private func load(_ id: Int) async -> UIImage? {
        if let img = cached(id) { return img }
        let file = folder.appendingPathComponent("\(id).jpg")
        if let img = UIImage(contentsOfFile: file.path) {
            thumbCache.setObject(img, forKey: id as NSNumber)
            // Seen now: the last to go when space runs out.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return img
        }

        await acquire()
        defer { release() }
        // The episode on screen goes first.
        await SmartCache.shared.playerFirst()
        if Task.isCancelled { return nil }
        if let img = UIImage(contentsOfFile: file.path) { return img }

        do {
            var asset: AVURLAsset
            var known: Double?
            // A downloaded episode gives its frame from the phone, also offline.
            let saved = DownloadManager.folder().appendingPathComponent("\(id).mp4")
            if FileManager.default.fileExists(atPath: saved.path) {
                asset = AVURLAsset(url: saved)
            } else if let cached = await SmartCache.shared.wholeFile(id) {
                asset = AVURLAsset(url: cached)
            } else {
                if let at = failed[id], Date().timeIntervalSince(at) < SiteAnswers.fresh { return nil }
                let r = try await SitePriority.background { try await API.shared.episode(id) }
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
                asset = AVURLAsset(url: first)
                // A new episode is often on one server only.
                for (n, url) in ordered.enumerated() {
                    asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                    do {
                        known = try await asset.load(.duration).seconds
                        break
                    } catch {
                        if Task.isCancelled { return nil }
                        if n == ordered.count - 1 { throw error }
                    }
                }
            }
            if known == nil { known = try await asset.load(.duration).seconds }
            let length = known ?? 0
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
            if let jpg = img.jpegData(compressionQuality: 0.8) {
                try? jpg.write(to: file)
                savedSinceTrim += 1
                if savedSinceTrim >= 50 { savedSinceTrim = 0; trim() }
            }
            thumbCache.setObject(img, forKey: id as NSNumber)
            return img
        } catch {
            if !Task.isCancelled {
                log("Кадр серии \(id): \(error.localizedDescription)")
                if await SiteSync.shared.online { failed[id] = Date() }
            }
            return nil
        }
    }

    /// Starts the frames of the first episodes as soon as a title page has
    /// its list, before the rows ask: by the time they show, most are ready.
    /// Rows on screen still go first (the newest request is served first).
    /// They used to start all together; the newest request is served
    /// first, so the rows on screen came last, minutes later.
    func prefetch(_ ids: [Int]) {
        ahead = ids.filter { id in
            cached(id) == nil && !noVideo.contains(id)
                && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(id).jpg").path)
        }
        guard aheadRunner == nil, !ahead.isEmpty else { return }
        aheadRunner = Task(priority: .utility) { await self.runAhead() }
    }

    private func runAhead() async {
        while !ahead.isEmpty, !Task.isCancelled {
            let id = ahead.removeFirst()
            let task = Task(priority: .utility) { await self.load(id) }
            aheadNow = (id, task)
            _ = await task.value
            aheadNow = nil
        }
        aheadRunner = nil
    }

    /// Keeps the frames under `limit`, dropping the longest unseen first.
    func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys) else { return }
        var items = files.compactMap { f -> (url: URL, size: Int, at: Date)? in
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return nil }
            return (f, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
        var total = items.reduce(0) { $0 + $1.size }
        guard total > Self.limit else { return }
        items.sort { $0.at < $1.at }
        var removed = 0
        for item in items where total > Self.limit * 9 / 10 {
            try? FileManager.default.removeItem(at: item.url)
            total -= item.size
            removed += 1
        }
        log("Кадры серий: убрал \(removed) давно не открытых, осталось \(total / 1_048_576) МБ")
    }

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
