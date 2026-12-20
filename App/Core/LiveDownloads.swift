import ActivityKit
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Download progress in the Dynamic Island and on the lock screen. An iPad
/// has no island: there it is on the lock screen, and a banner drops down as
/// the downloads are left running and when they end. It shows only while the app is in the background: it starts as the app is left
/// with downloads still running and goes away when the app is opened again.
///
/// Once the app is suspended iOS keeps downloading but stops telling the
/// app how far it got, so the bar is given a start and an expected end and
/// fills by itself; each time iOS wakes the app (a file finished) it is
/// brought up to date.
@MainActor
final class LiveDownloads {
    static let shared = LiveDownloads()

    private var activity: Activity<DownloadActivityAttributes>?
    /// The whole queue, from the first download until none is left, finished
    /// ones included.
    private var batch: Set<Int> = []
    private var batchEnded = true
    private var progress = BatchProgress()
    private var inBackground = false
    private var lastUpdate = Date.distantPast
    private var lastState: DownloadActivityAttributes.ContentState?
    /// Bytes per second, smoothed.
    private var speed: Double = 0
    private var lastSample: (bytes: Int64, at: Date)?
    private var observers: [NSObjectProtocol] = []
    private var pending: Task<Void, Never>?
    /// Small inline covers for the island, by title slug.
    private var covers: [String: Data] = [:]
    /// Full covers saved in the shared folder, by title slug.
    private var coverFiles: [String: String] = [:]
    private var loadingCovers: Set<String> = []

    /// Where the progress can be seen on this device.
    private static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private static var place: String { isPad ? "на экране блокировки (у iPad нет острова)" : "в Dynamic Island" }

    /// The banner an iPad shows in the island's place; none on a phone,
    /// where the island itself is seen.
    private static func banner(_ state: DownloadActivityAttributes.ContentState) -> AlertConfiguration? {
        guard isPad else { return nil }
        return AlertConfiguration(title: "\(state.anime)", body: "\(state.line)", sound: .named("silence.caf"))
    }

    func watchBackground() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        // Started while the app is still in front (iOS refuses a new Live
        // Activity from the background), at the moment it is being left.
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil,
                                        queue: .main) { _ in
            MainActor.assumeIsolated { LiveDownloads.shared.leaving() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                        queue: .main) { _ in
            MainActor.assumeIsolated { LiveDownloads.shared.left() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                        queue: .main) { _ in
            MainActor.assumeIsolated { LiveDownloads.shared.returned() }
        })
        // Left over from a run that ended while the app wasn't running.
        Task {
            for a in Activity<DownloadActivityAttributes>.activities {
                await a.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    #if DEBUG
    /// UI tests, «-UITestLive YES»: an activity at 42 % as the app is left,
    /// with a cover made here; nothing is downloaded.
    private func showForTests() -> Bool {
        guard UserDefaults.standard.bool(forKey: "UITestLive"), activity == nil else { return false }
        let cover = UIGraphicsImageRenderer(size: CGSize(width: 250, height: 350)).image {
            UIColor.systemGreen.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 250, height: 350))
        }
        let state = DownloadActivityAttributes.ContentState(
            anime: "Чёрный клевер 2", line: "Серия 1", fraction: 0.42, done: 0, total: 1, etaStart: nil, etaEnd: nil,
            finished: false, failed: 0, cover: Self.tiny(cover),
            coverFile: UserDefaults.standard.bool(forKey: "UITestNoFile") ? nil : Self.saveShared(cover, slug: "ui-test"))
        do {
            activity = try Activity.request(attributes: DownloadActivityAttributes(),
                                            content: ActivityContent(state: state, staleDate: nil), pushType: nil)
        } catch {
            log("Проверочный Эфир активности не запустился: \(error.localizedDescription)")
        }
        return true
    }
    #endif

    private func leaving() {
        #if DEBUG
        if showForTests() { return }
        #endif
        let active = DownloadManager.shared.active
        // An iPad may be showing them itself.
        guard !active.isEmpty, activity == nil, !ContinuedDownload.shared.isRunning else { return }
        if let problem = WidgetCheck.problem {
            // It would stay empty.
            log("Прогресс скачивания не покажу: \(problem)")
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            log("Прогресс скачивания не покажу: «Эфир активности» выключен в настройках \(Self.isPad ? "iPad" : "iPhone") для AnimeLib")
            return
        }
        track()
        let state = makeState()
        do {
            activity = try Activity.request(attributes: DownloadActivityAttributes(),
                                            content: ActivityContent(state: state, staleDate: nil),
                                            pushType: nil)
            lastState = state
            lastUpdate = Date()
            log("Прогресс скачивания показан \(Self.place), обложка: \(state.coverFile == nil ? "без файла" : "файл"), \(state.cover.map { "вложено \($0.count) байт" } ?? "без вложенной")")
        } catch {
            log("Прогресс скачивания не запустился: \(error.localizedDescription) (\(error))")
        }
    }

    /// The app is out of sight now, so a banner is not over the app itself.
    private func left() {
        inBackground = true
        guard let activity, let state = lastState, let banner = Self.banner(state) else { return }
        send(activity, ActivityContent(state: state, staleDate: nil), banner)
    }

    /// A short background task, so the update is sent before iOS suspends
    /// the app.
    private func send(_ activity: Activity<DownloadActivityAttributes>,
                      _ content: ActivityContent<DownloadActivityAttributes.ContentState>,
                      _ banner: AlertConfiguration? = nil, end: Bool = false) {
        let bg = UIApplication.shared.beginBackgroundTask(withName: "live-activity")
        let before = pending
        pending = Task {
            await before?.value
            if !end || banner != nil { await activity.update(content, alertConfiguration: banner) }
            // The result stays on the lock screen until it is swiped away
            // (iOS takes it down itself after a few hours).
            if end { await activity.end(content, dismissalPolicy: .default) }
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) }
        }
    }

    private func returned() {
        inBackground = false
        lastState = nil
        guard let a = activity else { return }
        activity = nil
        pending?.cancel()
        Task { await a.end(nil, dismissalPolicy: .immediate) }
    }

    // MARK: The iPad's own progress

    /// A download was asked for by a tap.
    func asked() {
        let active = DownloadManager.shared.active
        guard !active.isEmpty, !ContinuedDownload.shared.isRunning else { return }
        track()
        let state = makeState()
        ContinuedDownload.shared.begin(title: state.anime, line: state.line)
    }

    /// nil: nothing is being downloaded.
    var current: DownloadActivityAttributes.ContentState? {
        guard !DownloadManager.shared.active.isEmpty else { return nil }
        track()
        return makeState()
    }

    /// Keeps `batch`: what is loading or about to is added, and the first
    /// download after all have ended begins a new one.
    private func track() {
        let dm = DownloadManager.shared
        let running = dm.planned.union(dm.active.map(\.id))
        if running.isEmpty { batchEnded = true; return }
        if batchEnded { batch = []; progress = BatchProgress(); batchEnded = false }
        batch.formUnion(running)
    }

    /// The system shows the progress from now on.
    func replaced() {
        guard let a = activity else { return }
        activity = nil
        Task { await a.end(nil, dismissalPolicy: .immediate) }
    }

    /// Called on each piece of news from the downloads; updates go out at
    /// most every few seconds unless something finished or failed.
    func refresh(force: Bool) {
        sample()
        track()
        if ContinuedDownload.shared.isRunning {
            return ContinuedDownload.shared.show(makeState())
        }
        guard let activity else { return }
        let state = makeState()
        guard state != lastState else { return }
        let due = Date().timeIntervalSince(lastUpdate) > 5
        guard force || due || state.finished else { return }
        lastState = state
        lastUpdate = Date()
        let content = ActivityContent(state: state, staleDate: nil)
        if state.finished {
            self.activity = nil
            send(activity, content, Self.banner(state), end: true)
        } else {
            send(activity, content)
        }
    }

    /// Waits for the last update to be sent (iOS woke the app for finished
    /// downloads and wants it back asleep soon).
    func flush() async {
        await pending?.value
    }

    private func sample() {
        let now = Date()
        let bytes = DownloadManager.shared.active.reduce(Int64(0)) { $0 + $1.received }
        defer { lastSample = (bytes, now) }
        guard let last = lastSample else { return }
        let dt = now.timeIntervalSince(last.at)
        let db = bytes - last.bytes
        guard dt > 0.3, db >= 0 else { return }
        let v = Double(db) / dt
        speed = speed == 0 ? v : speed * 0.7 + v * 0.3
    }

    private func makeState() -> DownloadActivityAttributes.ContentState {
        let dm = DownloadManager.shared
        let items = batch.compactMap { dm.items[$0] }.sorted { $0.added < $1.added }
        // Picked, the server not asked about them yet.
        let planned = dm.planned.filter { dm.items[$0]?.isActive != true }
        let done = items.filter { $0.state == .done }.count
        let failed = items.filter { $0.state == .failed }.count
        let active = items.filter(\.isActive)
        let total = max(Set(items.map(\.id)).union(planned).count, 1)
        let parts = items.filter { $0.state != .failed && !planned.contains($0.id) }.map {
            BatchProgress.Part(id: $0.id, received: $0.received, total: $0.total, quality: $0.quality, isDone: $0.state == .done)
        } + planned.map { BatchProgress.Part(id: $0, quality: active.first?.quality ?? 0) }
        let (bytesDone, bytesTotal) = BatchProgress.bytes(parts)
        let fraction = progress.fraction(parts)
        let finished = active.isEmpty && planned.isEmpty
        let current = active.first
        let anime = current?.anime.title ?? items.first?.anime.title ?? "AnimeLib"
        var line: String
        if finished {
            if done == 0 {
                line = "Не скачалось"
            } else if failed > 0 {
                line = "Скачано \(done) из \(total)"
            } else {
                line = done == 1 ? "Серия на телефоне" : "\(done) \(Self.episodes(done)) на телефоне"
            }
        } else {
            line = current?.episode.title ?? "Скачивание"
            if total > 1 { line += " · \(done + 1) из \(total)" }
        }
        var start: Date?
        var end: Date?
        let left = Double(max(bytesTotal - bytesDone, 0))
        if !finished, speed > 10_000, fraction < 0.98, left > 0 {
            let r: Double = left / speed
            let length: Double = r / max(1 - fraction, 0.02)
            let now = Date()
            end = now.addingTimeInterval(r)
            start = now.addingTimeInterval(r - length)
        }
        let shownAnime = current?.anime ?? items.first?.anime
        let cover = shownAnime.flatMap { coverData($0) }
        let file = shownAnime.flatMap { coverFiles[$0.slug] }
        var state = DownloadActivityAttributes.ContentState(
            anime: anime, line: line, fraction: min(max(fraction, 0), 1), done: done, total: total,
            etaStart: start, etaEnd: end, finished: finished, failed: failed, cover: cover, coverFile: file)
        // Over the 4 KB cap iOS drops the update; the shared file still has the cover.
        if let size = try? JSONEncoder().encode(state).count, size > 3900 { state.cover = nil }
        return state
    }

    /// Makes the island's cover ready ahead of time (called as a download
    /// starts, while the app is still in front and can load pictures).
    func prepareCover(_ anime: Anime) {
        _ = coverData(anime)
    }

    /// The cover for a title if it is ready; otherwise it is loaded and the
    /// island is updated once it arrives.
    private func coverData(_ anime: Anime) -> Data? {
        if let d = covers[anime.slug] { return d }
        if coverFiles[anime.slug] != nil { return nil }
        // The full cover, not the site's small thumbnail: it is shrunk here anyway.
        guard let url = anime.cover ?? anime.thumb else { return nil }
        if let img = ImageLoader.shared.cached(url) {
            let d = Self.tiny(img)
            covers[anime.slug] = d
            coverFiles[anime.slug] = Self.saveShared(img, slug: anime.slug)
            if d == nil, coverFiles[anime.slug] == nil { log("Обложка для Dynamic Island не получилась") }
            return d
        }
        guard !loadingCovers.contains(anime.slug) else { return nil }
        loadingCovers.insert(anime.slug)
        let slug = anime.slug
        Task {
            let img = await ImageLoader.shared.image(url)
            let data = img.flatMap { Self.tiny($0) }
            let file = img.flatMap { Self.saveShared($0, slug: slug) }
            LiveDownloads.shared.coverArrived(slug, data, file)
        }
        return nil
    }

    private func coverArrived(_ slug: String, _ data: Data?, _ file: String?) {
        loadingCovers.remove(slug)
        guard data != nil || file != nil else {
            log("Обложка для Dynamic Island не получилась")
            return
        }
        covers[slug] = data
        coverFiles[slug] = file
        refresh(force: true)
    }

    /// The cover at the size the lock screen shows it (3× its points),
    /// saved where the widget reads it. A bigger picture can stop the
    /// activity from showing at all.
    nonisolated private static func saveShared(_ image: UIImage, slug: String) -> String? {
        guard let folder = SharedCovers.folder else { return nil }
        let name = SharedCovers.fileName(slug)
        let small = crop(image, to: CGSize(width: 120, height: 170))
        guard let data = small.jpegData(compressionQuality: 0.85) else { return nil }
        do {
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    /// The most the small cover may take: the activity's data is capped at
    /// 4 KB and the picture goes there as base64 (a third bigger), next to
    /// the names.
    nonisolated static let tinyLimit = 2500

    /// The cover shrunk and squeezed until it is under `tinyLimit`. A plain
    /// JPEG: HEIC looks better, but on a phone the widget showed no picture.
    nonisolated static func tiny(_ image: UIImage) -> Data? {
        let sizes: [CGSize] = [CGSize(width: 114, height: 162), CGSize(width: 96, height: 136), CGSize(width: 84, height: 119),
                               CGSize(width: 72, height: 102), CGSize(width: 60, height: 85)]
        let qualities: [CGFloat] = [0.55, 0.4, 0.28]
        let limit = Self.tinyLimit
        for size in sizes {
            guard let cg = crop(image, to: size).cgImage else { continue }
            for q in qualities {
                if let d = encode(cg, type: .jpeg, quality: q), d.count <= limit { return d }
            }
        }
        return nil
    }

    nonisolated private static func encode(_ image: CGImage, type: UTType, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil)
        else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Fills `size` (in pixels) with the picture, cutting what sticks out.
    nonisolated private static func crop(_ image: UIImage, to size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let src = image.size
        let sx: CGFloat = size.width / max(src.width, 1)
        let sy: CGFloat = size.height / max(src.height, 1)
        let scale: CGFloat = max(sx, sy)
        let w: CGFloat = src.width * scale
        let h: CGFloat = src.height * scale
        let x: CGFloat = (size.width - w) / 2
        let y: CGFloat = (size.height - h) / 2
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(x: x, y: y, width: w, height: h))
        }
    }

    /// «серия», «серии», «серий» for a count.
    static func episodes(_ n: Int) -> String {
        let a = n % 100, b = n % 10
        if (11...14).contains(a) { return "серий" }
        if b == 1 { return "серия" }
        if (2...4).contains(b) { return "серии" }
        return "серий"
    }
}
