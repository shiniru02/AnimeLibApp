import AVFoundation
import Foundation
import Observation
import UIKit

/// One episode saved for watching without the internet.
struct DownloadItem: Codable, Identifiable, Hashable {
    enum State: String, Codable { case waiting, downloading, failed, done }

    /// The episode's id: one file per episode.
    let id: Int
    let anime: Anime
    let animeId: Int?
    let episode: Episode
    let translation: Translation
    let quality: Int
    var state: State
    var received: Int64 = 0
    var total: Int64 = 0
    /// Paths inside «Скачанное» (`Title/806 серия.mp4`), seen in Files;
    /// a bare name is in the old hidden folder (before 2.59.2). Relative:
    /// the app's own path changes when it is installed again.
    var file: String?
    var subtitleFile: String?
    var subtitleFormat: String?
    var error: String?
    var urls: [URL]
    var urlIndex = 0
    let added: Date
    /// Skip marks found once it was saved, for watching offline.
    var skips: [SkipSegment]?
    /// The version of the sound search that found them; nil: before 2.59.1.
    var skipsBy: Int?
    /// Everything was read when they were found (not without internet).
    var skipsFull: Bool?
    /// When they were last looked for.
    var skipsAt: Date?

    var fraction: Double { total > 0 ? min(Double(received) / Double(total), 1) : 0 }
    var isActive: Bool { state == .waiting || state == .downloading }
}

/// A title's episode list, kept so downloaded episodes open in order offline.
struct DownloadTitle: Codable {
    let anime: Anime
    var animeId: Int?
    var episodes: [Episode]
}

/// Downloads episodes. While the app is in front, by itself, as fast as the
/// connection goes, into `<id>.part`; as it is left, the rest of the file is
/// handed to the system's background transfer, which is slower but keeps
/// coming while the app is suspended, because iOS moves it in a process of
/// its own. iOS stops it only when the app is swiped away in the app
/// switcher; the app picks it up again on next launch.
///
/// An episode the player is saving at this moment is not fetched a second
/// time: the download goes by the player's file and takes it when it is whole.
@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    private(set) var items: [Int: DownloadItem] = [:]
    private(set) var titles: [String: DownloadTitle] = [:]

    /// The system's transfers, for the app out of sight.
    @ObservationIgnored private var tasks: [Int: URLSessionDownloadTask] = [:]
    /// The app's own, while it is in front.
    @ObservationIgnored private var fetchers: [Int: PartsFetcher] = [:]
    /// Episodes the player is saving: their files are taken from it.
    @ObservationIgnored private var following: Set<Int> = []
    @ObservationIgnored private var startedAt: [Int: Date] = [:]
    /// Going on from iOS's own half of a file, which only it can read.
    @ObservationIgnored private var resumed: Set<Int> = []
    @ObservationIgnored private var away = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Kodik episodes a new address is being asked for, and when each was
    /// last given one: a file refused right after that has failed.
    @ObservationIgnored private var renewing: Set<Int> = []
    /// When each download became watched: its file goes half an hour later
    /// (kept across launches; unmarked in time, it stays).
    @ObservationIgnored private var watchedAt: [Int: Date] = {
        let raw = UserDefaults.standard.dictionary(forKey: "downloadWatchedAt") as? [String: Double] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in Int(k).map { ($0, Date(timeIntervalSince1970: v)) } })
    }()
    @ObservationIgnored private var deleteTimer: Task<Void, Never>?
    /// Half an hour; UI tests set seconds with «-UITestDeleteDelay».
    nonisolated static var deleteDelay: TimeInterval {
        let test = UserDefaults.standard.double(forKey: "UITestDeleteDelay")
        return test > 0 ? test : 30 * 60
    }
    @ObservationIgnored private var renewedAt: [Int: Date] = [:]
    /// Given by iOS when it woke the app for finished downloads; called once
    /// everything is saved, so iOS can put the app back to sleep.
    @ObservationIgnored var backgroundCompletion: (() -> Void)?
    private let delegate = DownloadDelegate()
    @ObservationIgnored private var session: URLSession!

    /// Episodes downloaded at the same time; the rest wait in a queue. The
    /// server's limit on connections isn't enough: over HTTP/2 every
    /// transfer shares one connection.
    static let atOnce = 2

    static var sessionId: String { (Bundle.main.bundleIdentifier ?? "animelib") + ".downloads" }

    private init() {
        load()
        #if DEBUG
        seedForTests()
        #endif
        let cfg = URLSessionConfiguration.background(withIdentifier: Self.sessionId)
        cfg.sessionSendsLaunchEvents = true
        cfg.isDiscretionary = false
        cfg.httpMaximumConnectionsPerHost = Self.atOnce
        session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        let nc = NotificationCenter.default
        // While the app is still in front: what is asked for from the
        // background iOS puts off as it likes.
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DownloadManager.shared.leaving() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DownloadManager.shared.returned() }
        })
        // After this object exists: the check reaches DownloadManager.shared.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { DownloadManager.shared.reconcile() }
        }
    }

    #if DEBUG
    /// UI tests, «-UITestSaved YES»: the first two episodes of «Чёрный
    /// клевер 2» are saved, half a minute of video each, not watched.
    private func seedForTests() {
        func fixture(_ name: String) -> JSON? {
            Bundle.main.url(forResource: name, withExtension: "json")
                .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSON.parse($0).data }
        }
        let slug = "26289--black-clover-2nd-season-anime"
        // Saved by an earlier test: they would play instead of the cache, and
        // a downloaded episode isn't shown in the cache.
        if API.offline || ProcessInfo.processInfo.arguments.contains("-UITestSlowEpisodes")
            || UserDefaults.standard.bool(forKey: "UITestCache") {
            for id in [143_259, 146_857] where items[id] != nil {
                removeFiles(id)
                items[id] = nil
            }
        }
        guard UserDefaults.standard.bool(forKey: "UITestSaved"),
              let list = fixture("api_episodes_" + slug), let info = fixture("api_episodes_143259"),
              let t = info["players"].array.compactMap(Translation.init).first,
              let video = Bundle.main.url(forResource: "api_saved", withExtension: "mp4") else { return }
        let anime = Anime(slug: slug, title: "Чёрный клевер 2", cover: nil)
        let episodes = list.array.enumerated().compactMap { Episode($0.element, index: $0.offset) }
        titles[slug] = DownloadTitle(anime: anime, animeId: 26289, episodes: episodes)
        let size = Self.size(video)
        // Beside the cache's (its first two): other episodes, as a download
        // takes the cache's place.
        let cached = UserDefaults.standard.bool(forKey: "UITestCache")
        for e in episodes.dropFirst(cached ? 2 : 0).prefix(2) {
            removeFiles(e.id)
            try? FileManager.default.copyItem(at: video, to: Self.folder().appendingPathComponent("\(e.id).mp4"))
            items[e.id] = DownloadItem(id: e.id, anime: anime, animeId: 26289, episode: e, translation: t, quality: 360,
                                       state: .done, received: size, total: size, file: "\(e.id).mp4", urls: [], added: Date())
        }
        Store.shared.forget(slug, episodes)
        // Offline: the first one was begun, and its marks were found when it was saved.
        if API.offline, let first = episodes.first {
            items[first.id]?.skips = [SkipSegment(kind: .opening, from: 12, to: 20, source: "звук")]
            items[first.id]?.skipsBy = SkipDetector.algorithm
            items[first.id]?.skipsFull = true
            items[first.id]?.skipsAt = Date()
            Store.shared.record(anime: anime, episode: first, position: 3, duration: 30, force: true)
        }
        // Into «Скачанное», as a download made now.
        _ = Self.shelveAll(&items)
        save()
    }
    #endif

    // MARK: Questions

    func item(_ episodeId: Int) -> DownloadItem? { items[episodeId] }

    #if DEBUG
    func putForTests(_ i: DownloadItem?, id: Int) { items[id] = i }
    #endif

    /// A finished download whose file is still there.
    func local(_ episodeId: Int) -> DownloadItem? {
        guard let i = items[episodeId], i.state == .done, let f = i.file else { return nil }
        return FileManager.default.fileExists(atPath: Self.url(f).path) ? i : nil
    }

    func fileURL(_ item: DownloadItem) -> URL? {
        item.file.map(Self.url)
    }

    func subtitleURL(_ item: DownloadItem) -> URL? {
        item.subtitleFile.map(Self.url)
    }

    /// The saved video of an episode, for its frame and length.
    nonisolated static func savedVideo(_ id: Int) async -> URL? {
        await MainActor.run { shared.local(id).flatMap { shared.fileURL($0) } }
    }

    /// Picked with others, not asked about yet.
    private(set) var planned: Set<Int> = []
    /// The same by title, so that deleting a title stops them.
    @ObservationIgnored private var plannedTitles: [String: Set<Int>] = [:]

    var active: [DownloadItem] { items.values.filter(\.isActive) }

    var bytesOnDisk: Int64 {
        items.values.filter { $0.state == .done }.reduce(0) { $0 + $1.total }
    }

    // MARK: Actions

    /// Starts downloading an episode in the given dub and quality.
    func start(anime: Anime, animeId: Int?, episodes: [Episode], episode: Episode,
               translation t: Translation, quality: Int, oneOfMany: Bool = false) async {
        guard items[episode.id]?.isActive != true, let source = await Self.source(t, quality: quality),
              items[episode.id]?.isActive != true else { return }
        // One of several, deleted while its address was asked for.
        if oneOfMany, !planned.contains(episode.id) { return }
        removeFiles(episode.id)
        var title = titles[anime.slug] ?? DownloadTitle(anime: anime, animeId: animeId, episodes: episodes)
        if !episodes.isEmpty { title.episodes = episodes }
        if title.animeId == nil { title.animeId = animeId }
        titles[anime.slug] = title
        items[episode.id] = DownloadItem(id: episode.id, anime: anime, animeId: animeId, episode: episode,
                                         translation: t, quality: source.quality, state: .waiting,
                                         urls: source.urls, added: Date())
        log("Скачивание: \(anime.title), \(episode.label), \(t.team), \(source.quality)p\(t.isKodik ? ", Kodik" : "")")
        if source.urls.isEmpty { noFile(episode.id) }
        LiveDownloads.shared.prepareCover(anime)
        save()
        pump()
        LiveDownloads.shared.asked()
        if !t.subtitles.isEmpty { Task { await fetchSubtitles(episode.id, t) } }
    }

    /// Where a dub's file is, in this quality or the nearest to it: on
    /// AnimeLib's servers, or the file Kodik gives. No addresses: Kodik
    /// didn't give them now.
    static func source(_ t: Translation, quality: Int, fresh: Bool = false) async -> (quality: Int, urls: [URL])? {
        if t.isNative {
            guard let q = t.qualities.first(where: { $0.quality == quality }) ?? t.pick(quality) else { return nil }
            let urls = await VideoWarmup.shared.fastestFirst(await API.shared.videoURLs(t, q))
            return urls.isEmpty ? nil : (q.quality, urls)
        }
        guard t.isKodik, let page = t.src.flatMap({ URL.lib($0) }) else { return nil }
        let files = (await PlayerModel.kodikLinks(page, fresh) ?? [:]).compactMapValues(KodikStream.file)
        let have = files.keys.sorted(by: >)
        let limit = quality == 0 ? Int.max : quality
        guard let q = have.first(where: { $0 <= limit }) ?? have.last, let url = files[q] else { return (quality, []) }
        return (q, [url])
    }

    /// The dub for one of several episodes: the one picked, AnimeLib's
    /// player before Kodik, else the one this title is watched in.
    static func dub(_ list: [Translation], teamId: Int?, slug: String) -> Translation? {
        let sorted = TranslationPicker.sorted(list, slug: slug)
        return teamId.flatMap { id in sorted.first { $0.teamId == id } } ?? TranslationPicker.choose(sorted, slug: slug)
    }

    /// Several episodes at once, one after another: each in the dub picked
    /// (or the one chosen for the title) and the nearest quality to `quality`.
    func startMany(anime: Anime, animeId: Int?, episodes all: [Episode], picks: [Episode],
                   teamId: Int?, quality: Int) async {
        log("Скачивание нескольких серий: \(anime.title), \(picks.count) шт.")
        // All are counted from the start, not as each one's turn to be asked about comes.
        let wanted = Set(picks.map(\.id).filter { items[$0].map { !$0.isActive && $0.state != .done } ?? true })
        planned.formUnion(wanted)
        plannedTitles[anime.slug, default: []].formUnion(wanted)
        defer { plannedTitles[anime.slug]?.subtract(wanted) }
        for ep in picks {
            defer {
                planned.remove(ep.id)
                for id in waitingForNeighbours { findMissingSkips(id) }
                LiveDownloads.shared.refresh(force: false)
            }
            // Taken off by «Удалить» while the ones before it were asked about.
            guard planned.contains(ep.id) else { continue }
            if let i = items[ep.id], i.isActive || i.state == .done { continue }
            guard let info = try? await SitePriority.background({ try await API.shared.episode(ep.id) }) else {
                log("Серия \(ep.number): не удалось узнать озвучки, пропускаю")
                continue
            }
            guard let t = Self.dub(info.translations, teamId: teamId, slug: anime.slug) else {
                log("Серия \(ep.number): нет озвучки, пропускаю")
                continue
            }
            guard planned.contains(ep.id) else { continue }
            await start(anime: anime, animeId: animeId ?? info.animeId, episodes: all, episode: ep,
                        translation: t, quality: quality, oneOfMany: true)
        }
    }

    /// Stops whatever brings the episode.
    private func stop(_ id: Int) {
        tasks[id]?.cancel()
        tasks[id] = nil
        fetchers[id]?.cancel()
        fetchers[id] = nil
        following.remove(id)
        startedAt[id] = nil
    }

    private func isRunning(_ id: Int) -> Bool { tasks[id] != nil || fetchers[id] != nil || following.contains(id) }
    private var running: Int { tasks.count + fetchers.count + following.count }

    func cancel(_ id: Int) {
        stop(id)
        remove(id)
        // A transfer the app lost track of (made before a restart, or a
        // second try on another server) is found by its label and stopped too.
        session.getAllTasks { all in
            for t in all where DownloadLabel(t.taskDescription)?.id == id { t.cancel() }
        }
        log("Скачивание серии id \(id) отменено")
        pump()
    }

    func delete(_ id: Int) {
        stop(id)
        remove(id)
        pump()
    }

    /// «Удалять просмотренные»: a watched episode's file goes half an hour
    /// after it became watched, and not while it plays.
    func watched(_ id: Int) {
        guard Prefs.deleteWatchedDownloads, let i = items[id], i.state == .done else { return }
        if watchedAt[id] == nil {
            watchedAt[id] = Date()
            saveWatchedAt()
            log("Серия \(i.episode.number) «\(i.anime.title)» просмотрена — файл удалится через 30 мин")
        }
        removeWatched()
    }

    /// Every watched download whose half hour is up, when the setting is on;
    /// the next one is waited for.
    func removeWatched() {
        deleteTimer?.cancel()
        deleteTimer = nil
        guard Prefs.deleteWatchedDownloads else { return }
        let now = Date()
        var next: Date?
        var changed = false
        for (id, i) in items where i.state == .done {
            guard Store.shared.progress[id]?.watched == true else {
                // The mark was taken off in time: the file stays.
                if watchedAt.removeValue(forKey: id) != nil { changed = true }
                continue
            }
            let at = watchedAt[id] ?? now
            if watchedAt[id] == nil { watchedAt[id] = at; changed = true }
            let due = at.addingTimeInterval(Self.deleteDelay)
            if due <= now, NowPlaying.shared.model?.episode.id != id {
                log("Серия \(i.episode.number) «\(i.anime.title)» просмотрена полчаса назад — удаляю скачанный файл")
                watchedAt[id] = nil
                changed = true
                delete(id)
            } else {
                next = min(next ?? due, max(due, now.addingTimeInterval(1)))
            }
        }
        for id in watchedAt.keys where items[id] == nil { watchedAt[id] = nil; changed = true }
        if changed { saveWatchedAt() }
        if let next {
            deleteTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow))
                guard !Task.isCancelled else { return }
                self?.removeWatched()
            }
        }
    }

    private func saveWatchedAt() {
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: watchedAt.map { (String($0.key), $0.value.timeIntervalSince1970) }),
                                  forKey: "downloadWatchedAt")
    }

    func deleteAll() {
        planned.removeAll()
        for id in Array(items.keys) { delete(id) }
        titles.removeAll()
        save()
    }

    func deleteTitle(_ slug: String) {
        planned.subtract(plannedTitles[slug] ?? [])
        for i in items.values where i.anime.slug == slug { delete(i.id) }
    }

    func retry(_ id: Int) {
        guard var i = items[id], i.state == .failed else { return }
        i.error = nil
        i.urlIndex = 0
        // Kodik's address lives a few hours: a new one for every try.
        if i.translation.isKodik {
            items[id] = i
            renew(id)
            return
        }
        i.state = .waiting
        items[id] = i
        save()
        pump()
        LiveDownloads.shared.asked()
    }

    /// Asks Kodik for the file's address again and downloads from it.
    private func renew(_ id: Int) {
        guard var i = items[id], !renewing.contains(id) else { return }
        renewing.insert(id)
        // Waiting, but not for its turn: pump leaves it alone.
        i.state = .waiting
        items[id] = i
        log("Скачивание серии \(i.episode.number): прошу у Kodik новую ссылку")
        Task {
            let source = await Self.source(i.translation, quality: i.quality, fresh: true)
            renewing.remove(id)
            guard var now = items[id], now.isActive else { return }
            now.urls = source?.urls ?? []
            now.urlIndex = 0
            now.received = 0
            items[id] = now
            try? FileManager.default.removeItem(at: Self.resume(id))
            try? FileManager.default.removeItem(at: Self.part(id))
            if now.urls.isEmpty { noFile(id) } else { save() }
            pump()
        }
    }

    private func noFile(_ id: Int) {
        guard var i = items[id] else { return }
        log("Скачивание серии \(i.episode.number): Kodik не дал файл")
        i.state = .failed
        i.error = "Kodik не дал файл, попробуйте ещё раз"
        items[id] = i
        save()
    }

    // MARK: Transfers

    /// Starts queued episodes, oldest first, while fewer than `atOnce` run.
    /// Ones that were already loading (before a restart) go first.
    private func pump() {
        let queued = items.values
            .filter { $0.isActive && !isRunning($0.id) && !renewing.contains($0.id) }
            .sorted { ($0.state == .downloading ? 0 : 1, $0.added) < ($1.state == .downloading ? 0 : 1, $1.added) }
        for i in queued where running < Self.atOnce {
            begin(i.id)
        }
        for id in waitingForNeighbours { findMissingSkips(id) }
        LiveDownloads.shared.refresh(force: true)
    }

    private nonisolated static func resume(_ id: Int) -> URL { folder().appendingPathComponent("\(id).resume") }
    /// The start of the file, as far as it has come.
    nonisolated static func part(_ id: Int) -> URL { folder().appendingPathComponent("\(id).part") }
    nonisolated static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func begin(_ id: Int) {
        guard let i = items[id], i.urlIndex < i.urls.count else { return }
        if startedAt[id] == nil { startedAt[id] = Date() }
        if takeSaved(id) { return }
        let left = (away || UIApplication.shared.applicationState == .background) && !ContinuedDownload.shared.isRunning
        // What the system had begun it goes on with itself.
        if left || FileManager.default.fileExists(atPath: Self.resume(id).path) { hand(id) } else { fetch(id) }
    }

    // MARK: What the player has saved

    /// The episode was already saved by the player or is being saved right
    /// now: true when nothing more has to be fetched. Kodik's too: it plays
    /// in the app's player and is kept as AnimeLib's is.
    private func takeSaved(_ id: Int) -> Bool {
        guard let i = items[id] else { return false }
        // Whole in the cache: taken before the part the player has of it
        // (the episode playing now may be saved by it a second time).
        if let s = SmartCache.shared.part(episode: id, translation: i.translation.id, quality: i.quality), s.complete,
           take(s.file, s.bytes, whole: true, id) { return true }
        if let s = StreamCache.saved(episode: id, translation: i.translation.id, quality: i.quality) {
            if s.total > 0, s.start >= s.total { return take(s.file, s.total, whole: true, id) }
            if s.filling, !away {
                log("Скачивание серии \(i.episode.number): её уже сохраняет плеер, второй раз не качаю")
                following.insert(id)
                loading(id, s.bytes, s.total)
                return true
            }
            if s.start > Self.size(Self.part(id)) { return take(s.file, s.start, whole: false, id) }
        }
        if let s = SmartCache.shared.part(episode: id, translation: i.translation.id, quality: i.quality),
           s.complete || s.bytes > Self.size(Self.part(id)) {
            let done = take(s.file, s.bytes, whole: s.complete, id)
            // Half a file of the episodes ahead: it comes here from now on.
            if !s.complete { SmartCache.shared.remove(id) }
            return done
        }
        return false
    }

    /// Copies the first bytes of a saved file (the disk shares them, so it
    /// takes no time); true: that was the whole episode.
    private func take(_ file: URL, _ bytes: Int64, whole: Bool, _ id: Int) -> Bool {
        let fm = FileManager.default
        let part = Self.part(id)
        do {
            try? fm.removeItem(at: part)
            try? fm.removeItem(at: Self.resume(id))
            try fm.copyItem(at: file, to: part)
            let h = try FileHandle(forWritingTo: part)
            try h.truncate(atOffset: UInt64(bytes))
            try h.close()
        } catch {
            try? fm.removeItem(at: part)
            return false
        }
        log("Скачивание серии \(items[id]?.episode.number ?? "?"): \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) уже на устройстве, беру оттуда")
        if whole { finish(id, bytes) }
        return whole
    }

    /// News of a file the player saves: it grew, is whole, or was left.
    func streamMoved(_ id: Int) {
        guard following.contains(id), let i = items[id] else { return }
        let s = StreamCache.saved(episode: id, translation: i.translation.id, quality: i.quality)
        if let s, s.filling, s.start < s.total {
            progress(id, written: s.bytes, expected: s.total)
        } else {
            following.remove(id)
            begin(id)
        }
    }

    // MARK: In front

    private func loading(_ id: Int, _ received: Int64, _ total: Int64? = nil) {
        unshown[id] = nil
        guard var i = items[id] else { return }
        i.state = .downloading
        i.received = received
        if let total { i.total = total }
        items[id] = i
        save()
        LiveDownloads.shared.refresh(force: true)
    }

    /// The app's own transfer, from the byte the file stops at.
    private func fetch(_ id: Int) {
        guard let i = items[id], i.urlIndex < i.urls.count else { return }
        let part = Self.part(id)
        let from = Self.size(part)
        if from > 0 { log("Скачивание серии \(i.episode.number): продолжаю с \(ByteCountFormatter.string(fromByteCount: from, countStyle: .file))") }
        let f = i.translation.isKodik
            ? PartsFetcher(kodik: i.urls[i.urlIndex], file: part, from: from, headers: VideoWarmup.headers)
            : PartsFetcher(urls: Array(i.urls[i.urlIndex...]), file: part, from: from, headers: VideoWarmup.headers)
        fetchers[id] = f
        loading(id, from)
        SmartCache.shared.gate(f) { [weak self] in self?.fetchers[id] === f }
        Task {
            let outcome = await f.run { [weak self] got, total in
                guard let self, self.fetchers[id] === f else { return }
                self.progress(id, written: got, expected: total)
            }
            // Stopped here: cancelled, or handed to the system.
            guard fetchers[id] === f else { return }
            fetchers[id] = nil
            if f.given.count > 1 {
                log("Серверы серии \(i.episode.number): " + f.given.sorted { $0.value > $1.value }.map {
                    "\($0.key) \(ByteCountFormatter.string(fromByteCount: $0.value, countStyle: .file))"
                }.joined(separator: ", "))
            }
            switch outcome {
            case .done(let total) where total > 1_000_000:
                finish(id, total)
            case .done:
                try? FileManager.default.removeItem(at: part)
                badAnswer(id, status: 204)
            case .failed(let why):
                // Pieces aren't given here: the whole file, by the system.
                if f.refusal == 200 { return hand(id) }
                if let status = f.refusal {
                    // Every server was asked.
                    items[id]?.urlIndex = i.urls.count - 1
                    return badAnswer(id, status: status)
                }
                // A drop on the way: on from there. No connection at all: the
                // system waits for it to come back.
                if Self.size(part) > from + 1_000_000 { return pump() }
                log("Скачивание серии \(i.episode.number) прервалось (\(why)), дальше его ведёт система")
                hand(id)
            case .cancelled, .tooBig:
                pump()
            }
        }
    }

    private func finish(_ id: Int, _ bytes: Int64) {
        let fm = FileManager.default
        let name = "\(id).mp4"
        let dest = Self.folder().appendingPathComponent(name)
        do {
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: Self.part(id), to: dest)
            saved(id, file: name, bytes: bytes)
        } catch {
            failed(id, task: nil, error: error, resumeData: nil)
        }
    }

    // MARK: Out of sight

    /// Left (or a pull on the notifications: it looks the same): the
    /// system goes on from where the files stop.
    private func leaving() {
        away = true
        // An iPad lets the app go on by itself.
        guard !ContinuedDownload.shared.isRunning else { return }
        handAll()
    }

    /// The iPad doesn't let the app go on any more.
    func lostBackground() {
        if away { handAll() }
    }

    private func handAll() {
        let ids = Array(fetchers.keys) + Array(following)
        guard !ids.isEmpty else { return }
        for id in ids {
            fetchers[id]?.cancel()
            fetchers[id] = nil
            following.remove(id)
            begin(id)
        }
    }

    /// Back: what the system is not half through comes the fast way again,
    /// which is sooner even with its bytes lost (it has one connection, and
    /// Kodik gives each a third of a megabyte a second). The rest stays with
    /// it, unless the player has saved as much by now.
    private func returned() {
        away = false
        for (id, task) in tasks where !resumed.contains(id) {
            let from = DownloadLabel(task.taskDescription)?.from ?? 0
            let stream = items[id].flatMap { StreamCache.saved(episode: id, translation: $0.translation.id, quality: $0.quality) }
            let playerIsAhead = stream.map { $0.filling && $0.bytes >= from + task.countOfBytesReceived } ?? false
            guard playerIsAhead || task.countOfBytesReceived * 2 < task.countOfBytesExpectedToReceive
                || task.countOfBytesReceived < 10_000_000 else { continue }
            task.cancel()
            tasks[id] = nil
        }
        pump()
    }

    private func hand(_ id: Int) {
        guard var i = items[id], i.urlIndex < i.urls.count else { return }
        let task: URLSessionDownloadTask
        let resume = Self.resume(id)
        let from = Self.size(Self.part(id))
        if let data = try? Data(contentsOf: resume) {
            try? FileManager.default.removeItem(at: resume)
            task = session.downloadTask(withResumeData: data)
            resumed.insert(id)
            log("Скачивание серии id \(id): продолжаю с \(ByteCountFormatter.string(fromByteCount: i.received, countStyle: .file))")
        } else {
            resumed.remove(id)
            var req = URLRequest(url: i.urls[i.urlIndex])
            for (k, v) in VideoWarmup.headers { req.setValue(v, forHTTPHeaderField: k) }
            if from > 0 { req.setValue("bytes=\(from)-", forHTTPHeaderField: "Range") }
            task = session.downloadTask(with: req)
        }
        task.taskDescription = DownloadLabel(id: id, from: from).text
        tasks[id] = task
        i.state = .downloading
        items[id] = i
        save()
        task.resume()
        LiveDownloads.shared.refresh(force: true)
    }

    private func fetchSubtitles(_ id: Int, _ t: Translation) async {
        let sub = t.subtitles.first { $0.format == "vtt" } ?? t.subtitles.first { $0.format == "ass" } ?? t.subtitles.first
        guard let sub, let url = URL.lib(sub.src) else { return }
        var req = URLRequest(url: url, timeoutInterval: 20)
        for (k, v) in VideoWarmup.headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard var i = items[id] else { return }
            let name = Self.place(i, ext: sub.format)
            try data.write(to: Self.url(name))
            i.subtitleFile = name
            i.subtitleFormat = sub.format
            items[id] = i
            save()
        } catch {
            log("Субтитры для скачанной серии не загрузились: \(errorText(error))")
        }
    }

    /// iOS keeps transfers across launches; the list is matched with them.
    /// Ones iOS dropped (the app was swiped away) start again, from where
    /// they stopped when iOS left the part already loaded.
    private func reconcile() {
        for (id, i) in items where i.state == .done && local(id) == nil {
            log("Скачанный файл серии id \(id) пропал, убираю из списка")
            remove(id)
        }
        session.getAllTasks { all in
            let pairs: [(Int, URLSessionDownloadTask)] = all.compactMap { t in
                guard let d = t as? URLSessionDownloadTask, let id = DownloadLabel(t.taskDescription)?.id else { return nil }
                return (id, d)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { DownloadManager.shared.attach(pairs) }
            }
        }
    }

    private func attach(_ pairs: [(Int, URLSessionDownloadTask)]) {
        for (id, task) in pairs {
            if items[id]?.isActive == true, fetchers[id] == nil, !following.contains(id) { tasks[id] = task } else { task.cancel() }
        }
        let lost = items.values.filter { $0.state == .downloading && !isRunning($0.id) }
        for i in lost {
            log("Скачивание серии \(i.episode.number) «\(i.anime.title)» прервалось, запускаю снова")
        }
        pump()
    }

    // MARK: Events from the transfer (main thread)

    /// The newest bytes of each download, not yet on screen.
    @ObservationIgnored private var unshown: [Int: (written: Int64, expected: Int64)] = [:]
    @ObservationIgnored private var shownAt = Date.distantPast

    /// Every screen that shows downloads redraws when `items` changes, so
    /// the bytes of all downloads go in together, twice a second, instead
    /// of with each piece of each file.
    fileprivate func progress(_ id: Int, written: Int64, expected: Int64) {
        guard let i = items[id], i.isActive else { return }
        unshown[id] = (written, expected)
        guard i.state != .downloading || Date().timeIntervalSince(shownAt) >= 0.5 else { return }
        shownAt = Date()
        var all = items
        for (key, p) in unshown {
            // Started just now, or still going: a download paused or done
            // since keeps what it shows.
            guard var x = all[key], key == id ? x.isActive : x.state == .downloading else { continue }
            x.state = .downloading
            x.received = p.written
            if p.expected > 0 { x.total = p.expected }
            all[key] = x
        }
        unshown.removeAll()
        items = all
        LiveDownloads.shared.refresh(force: false)
    }

    fileprivate func saved(_ id: Int, file: String, bytes: Int64) {
        guard var i = items[id] else {
            try? FileManager.default.removeItem(at: Self.url(file))
            return
        }
        i.state = .done
        i.file = Self.shelve(i, file) ?? file
        i.total = bytes
        i.received = bytes
        i.error = nil
        items[id] = i
        tasks[id] = nil
        SmartCache.shared.downloaded(id)
        let secs = startedAt.removeValue(forKey: id).map { " за \(Int(Date().timeIntervalSince($0))) с" } ?? ""
        save()
        log("Скачано: \(i.anime.title), \(i.episode.label), \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))\(secs)")
        pump()
        Task { await SkipDetector.shared.onPhone(id) }
        findMissingSkips(id)
    }

    /// The skip marks of a saved episode in this dub, for watching offline.
    func skips(_ episodeId: Int, _ t: Translation) -> [SkipSegment]? {
        guard let i = items[episodeId], i.state == .done, i.translation.isKodik == t.isKodik,
              i.translation.teamId == t.teamId, i.translation.typeId == t.typeId else { return nil }
        return i.skips
    }

    /// «Пересчитать»: the marks kept with the file are found anew.
    func forgetSkips(_ episodeId: Int) {
        guard items[episodeId]?.skips != nil else { return }
        items[episodeId]?.skipsBy = nil
        save()
    }

    /// Its kept marks are to be looked for again (see `SkipsAhead.stale`).
    func skipsStale(_ episodeId: Int) -> Bool {
        guard let i = items[episodeId], i.state == .done else { return false }
        return SkipsAhead.stale(i.skips, by: i.skipsBy, full: i.skipsFull, at: i.skipsAt)
    }

    /// Saved episodes whose marks weren't looked for yet (saved before 2.54.4,
    /// or the app was closed meanwhile).
    func findMissingSkips() {
        for id in items.keys { findMissingSkips(id) }
    }

    func findMissingSkips(_ id: Int) {
        guard let i = items[id], i.state == .done, !lookingForSkips.contains(id) else { return }
        // Two marks for one part, kept by a version before 2.56.3: found anew.
        let doubled = i.skips.map { PlayerModel.single($0).count < $0.count } ?? false
        // Found without internet, by an older search, or without the start or the end.
        let stale = SkipsAhead.stale(i.skips, by: i.skipsBy, full: i.skipsFull, at: i.skipsAt)
        guard i.skips == nil || ((doubled || stale) && SiteSync.shared.online) else { return }
        let coming = planned.union(items.values.filter(\.isActive).map(\.id))
        if SkipsAhead.waits(id, in: titles[i.anime.slug]?.episodes ?? [], coming: coming) {
            waitingForNeighbours.insert(id)
            return
        }
        waitingForNeighbours.remove(id)
        findSkips(id)
    }

    /// Looked for once the episodes beside them are here too.
    @ObservationIgnored private var waitingForNeighbours: Set<Int> = []

    @ObservationIgnored private var lookingForSkips: Set<Int> = []

    /// Marks for a saved episode: the bases now, while there is internet,
    /// and the sound from the file itself when «Искать опенинги по звуку» is on.
    private func findSkips(_ id: Int) {
        guard let i = items[id], i.translation.isSupported, let file = fileURL(i) else { return }
        lookingForSkips.insert(id)
        let episodes = titles[i.anime.slug]?.episodes ?? []
        Task {
            defer { lookingForSkips.remove(id) }
            let (marks, complete) = await SkipsAhead.find(anime: i.anime, episode: i.episode, translation: i.translation,
                                                          episodes: episodes, file: file)
            guard var x = items[id], x.state == .done else { return }
            // Nothing yet and something wasn't read: looked for again later.
            // Kept marks give way only to a search that read everything.
            guard x.skips == nil ? complete || !marks.isEmpty : complete else { return }
            let was = x.skips
            x.skips = marks
            x.skipsBy = SkipDetector.algorithm
            x.skipsFull = complete
            x.skipsAt = Date()
            items[id] = x
            save()
            let now = marks.isEmpty ? "нет" : SkipDetector.describe(marks)
            if let was, was != marks {
                log("Скачанная серия \(i.episode.number): метки пересчитаны — \(now) (были \(was.isEmpty ? "нет" : SkipDetector.describe(was)))")
            } else {
                log("Скачанная серия \(i.episode.number): метки для просмотра без сети — \(now)")
            }
        }
    }

    /// The system brought the rest of the file.
    fileprivate func joined(_ id: Int, _ bytes: Int64) {
        tasks[id] = nil
        guard items[id]?.isActive == true else { return removeFiles(id) }
        finish(id, bytes)
    }

    /// The start of the file isn't the one the rest was asked for: again.
    fileprivate func lostStart(_ id: Int) {
        tasks[id] = nil
        pump()
    }

    /// The server answered with something that isn't the video.
    fileprivate func badAnswer(_ id: Int, status: Int) {
        tasks[id] = nil
        guard var i = items[id] else { return }
        log("Скачивание серии id \(id): сервер \(i.urls[safe: i.urlIndex]?.host ?? "?") ответил \(status)")
        if i.translation.isKodik, renewedAt[id].map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            renewedAt[id] = Date()
            renew(id)
            pump()
            return
        }
        VideoWarmup.shared.forget(i.urls[safe: i.urlIndex]?.host)
        if i.urlIndex + 1 < i.urls.count {
            i.urlIndex += 1
            i.received = 0
            items[id] = i
            begin(id)
        } else {
            i.state = .failed
            i.error = "Сервер не отдал видео (HTTP \(status))"
            items[id] = i
            save()
            pump()
        }
    }

    fileprivate func failed(_ id: Int, task: Int?, error: Error, resumeData: Data?) {
        // A transfer that was already replaced by a new one.
        if let task, let current = tasks[id], current.taskIdentifier != task { return }
        tasks[id] = nil
        guard var i = items[id], i.isActive else { return }
        let e = error as NSError
        let reason = e.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] as? Int
        if e.domain == NSURLErrorDomain, e.code == NSURLErrorCancelled, resumeData == nil, reason == nil { return }
        if let resumeData {
            try? resumeData.write(to: Self.folder().appendingPathComponent("\(id).resume"))
        }
        // Swiped away in the app switcher: iOS stopped it; it goes on now.
        if reason == NSURLErrorCancelledReasonUserForceQuitApplication {
            log("Скачивание серии \(i.episode.number) остановилось, когда приложение закрыли из переключателя; продолжаю")
            begin(id)
            return
        }
        log("Скачивание серии \(i.episode.number) «\(i.anime.title)» прервалось: \(errorText(error))")
        i.state = .failed
        i.error = error.localizedDescription
        items[id] = i
        save()
        pump()
    }

    fileprivate func finishedEvents() {
        LiveDownloads.shared.refresh(force: true)
        guard let done = backgroundCompletion else { return }
        backgroundCompletion = nil
        Task {
            await LiveDownloads.shared.flush()
            done()
        }
    }

    // MARK: Storage

    private func remove(_ id: Int) {
        removeFiles(id)
        let slug = items[id]?.anime.slug
        items[id] = nil
        if let slug, !items.values.contains(where: { $0.anime.slug == slug }) { titles[slug] = nil }
        save()
        LiveDownloads.shared.refresh(force: true)
    }

    private func removeFiles(_ id: Int) {
        let fm = FileManager.default
        let dir = Self.folder()
        if let names = try? fm.contentsOfDirectory(atPath: dir.path) {
            for n in names where n.hasPrefix("\(id).") { try? fm.removeItem(at: dir.appendingPathComponent(n)) }
        }
        guard let i = items[id] else { return }
        for f in [i.file, i.subtitleFile].compactMap({ $0 }) where f.contains("/") {
            let url = Self.url(f)
            try? fm.removeItem(at: url)
            // The title's folder goes with its last episode.
            let title = url.deletingLastPathComponent()
            if (try? fm.contentsOfDirectory(atPath: title.path))?.isEmpty == true { try? fm.removeItem(at: title) }
        }
    }

    /// «Скачанное» in the app's Documents: Files shows it under «AnimeLib».
    /// Left out of iCloud backups, like the hidden folder before it.
    nonisolated static func shelf() -> URL {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var dir = docs.appendingPathComponent("Скачанное", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    /// Where a kept name is: in «Скачанное», or a bare one in the old folder.
    nonisolated static func url(_ name: String) -> URL {
        name.contains("/") ? shelf().appendingPathComponent(name) : folder().appendingPathComponent(name)
    }

    /// The title's folder name: no slashes or colons, which Files can't show.
    nonisolated static func folderName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.newlines).union(.controlCharacters)
        let clean = title.components(separatedBy: bad).joined(separator: " ")
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
        let short = String(clean.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return short.isEmpty ? "AnimeLib" : short
    }

    /// The name a file of the episode gets in «Скачанное»: `Title/806 серия.ext`;
    /// one taken by another episode gets the episode's id too.
    static func place(_ i: DownloadItem, ext: String) -> String {
        let dir = folderName(i.anime.title)
        let number = folderName(i.episode.number)
        let mine = Set([i.file, i.subtitleFile].compactMap { $0 })
        try? FileManager.default.createDirectory(at: shelf().appendingPathComponent(dir, isDirectory: true),
                                                 withIntermediateDirectories: true)
        for name in ["\(dir)/\(number) серия.\(ext)", "\(dir)/\(number) серия (\(i.id)).\(ext)"] {
            if mine.contains(name) || !FileManager.default.fileExists(atPath: url(name).path) { return name }
        }
        return "\(dir)/\(i.id).\(ext)"
    }

    /// Moves a file from the hidden folder into «Скачанное»; nil if it stays.
    static func shelve(_ i: DownloadItem, _ file: String) -> String? {
        guard !file.contains("/") else { return file }
        let ext = (file as NSString).pathExtension
        let name = place(i, ext: ext.isEmpty ? "mp4" : ext)
        do {
            try? FileManager.default.removeItem(at: url(name))
            try FileManager.default.moveItem(at: folder().appendingPathComponent(file), to: url(name))
            return name
        } catch {
            log("Скачанное: файл \(file) не перенёсся в «Файлы»: \(error.localizedDescription)")
            return nil
        }
    }

    /// Saved episodes still in the hidden folder go to «Скачанное»: how many moved.
    static func shelveAll(_ items: inout [Int: DownloadItem]) -> Int {
        var moved = 0
        for (id, i) in items where i.state == .done {
            var x = i
            if let f = i.file, !f.contains("/"), let name = shelve(x, f) { x.file = name }
            if let f = i.subtitleFile, !f.contains("/"), let name = shelve(x, f) { x.subtitleFile = name }
            if x != i { items[id] = x; moved += 1 }
        }
        return moved
    }

    /// Application Support/Downloads, left out of iCloud backups: the parts
    /// being loaded, and the files saved before 2.59.2.
    nonisolated static func folder() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("Downloads", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    private static var listURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("downloads.json")
    }

    private struct Saved: Codable {
        var items: [DownloadItem]
        var titles: [DownloadTitle]
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.listURL),
              let s = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        items = Dictionary(s.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Before 2.59.1 a known opening took the remembered tune's length
        // (3:46 for a 2:45 song): what the sound gave then is found again.
        var dropped = 0
        for (id, i) in items where i.skipsBy == nil {
            guard let list = i.skips else { continue }
            let kept = SkipsAhead.withoutOldSound(list)
            if kept.count != list.count { items[id]?.skips = kept; dropped += 1 }
        }
        if dropped > 0 {
            log("Скачанные серии: старые метки по звуку сброшены у \(dropped), найдутся заново")
            save()
        }
        // Before 2.59.2 the files were in a hidden folder: now in Files.
        let moved = Self.shelveAll(&items)
        if moved > 0 {
            log("Скачанное: \(moved) сер. перенесено в «Файлы» (На iPhone → AnimeLib → Скачанное)")
            save()
        }
        titles = Dictionary(s.titles.map { ($0.anime.slug, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func save() {
        let s = Saved(items: Array(items.values), titles: Array(titles.values))
        guard let data = try? JSONEncoder().encode(s) else { return }
        _ = Self.folder()
        try? data.write(to: Self.listURL, options: .atomic)
    }
}

/// What a system transfer brings: the episode, and the byte it starts at
/// when the start of the file is here already («123» or «123@5000»).
struct DownloadLabel: Equatable {
    let id: Int
    var from: Int64 = 0

    var text: String { from > 0 ? "\(id)@\(from)" : "\(id)" }

    init(id: Int, from: Int64 = 0) {
        self.id = id
        self.from = from
    }

    init?(_ text: String?) {
        let parts = (text ?? "").split(separator: "@")
        guard let first = parts.first, let id = Int(first) else { return nil }
        self.init(id: id, from: parts.count > 1 ? Int64(parts[1]) ?? 0 : 0)
    }
}

/// Puts the end of a file after its start.
enum FileTail {
    /// The whole file's size; nil: the start isn't what the end was asked for.
    static func append(_ tail: URL, to start: URL, at from: Int64) throws -> Int64? {
        // Longer is fine: a last piece came as the app was being left.
        guard DownloadManager.size(start) >= from else { return nil }
        let input = try FileHandle(forReadingFrom: tail)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: start)
        defer { try? output.close() }
        do {
            try output.truncate(atOffset: UInt64(from))
            try output.seekToEnd()
            while let piece = try input.read(upToCount: 4_000_000), !piece.isEmpty { try output.write(contentsOf: piece) }
            try output.synchronize()
        } catch {
            // No room: the start stays as it was.
            try? output.truncate(atOffset: UInt64(from))
            throw error
        }
        return try Int64(output.offset())
    }
}

/// Receives the transfer's events on its own thread and passes them to the
/// main thread. The finished file is moved right here, before returning, as
/// iOS deletes it afterwards.
final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var lastProgress: [Int: Date] = [:]

    private func main(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let label = DownloadLabel(downloadTask.taskDescription) else { return }
        let id = label.id
        // The whole file came although only its end was asked for.
        let from = (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 ? 0 : label.from
        lock.lock()
        let last = lastProgress[id] ?? .distantPast
        let due = Date().timeIntervalSince(last) > 0.5
        if due { lastProgress[id] = Date() }
        lock.unlock()
        guard due else { return }
        main { DownloadManager.shared.progress(id, written: from + totalBytesWritten,
                                                      expected: totalBytesExpectedToWrite > 0 ? from + totalBytesExpectedToWrite : 0) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let label = DownloadLabel(downloadTask.taskDescription) else { return }
        let id = label.id
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let fm = FileManager.default
        let bytes = ((try? fm.attributesOfItem(atPath: location.path))?[.size] as? NSNumber)?.int64Value ?? 0
        if label.from > 0, status == 206 {
            let part = DownloadManager.part(id)
            do {
                if let whole = try FileTail.append(location, to: part, at: label.from) {
                    main { DownloadManager.shared.joined(id, whole) }
                } else {
                    try? fm.removeItem(at: part)
                    main { DownloadManager.shared.lostStart(id) }
                }
            } catch {
                main { DownloadManager.shared.failed(id, task: nil, error: error, resumeData: nil) }
            }
            return
        }
        // An error page instead of the video: a few kilobytes of text.
        guard (200...299).contains(status), bytes > 1_000_000 else {
            main { DownloadManager.shared.badAnswer(id, status: status == 200 ? 204 : status) }
            return
        }
        let name = "\(id).mp4"
        let dest = DownloadManager.folder().appendingPathComponent(name)
        do {
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: location, to: dest)
            try? fm.removeItem(at: DownloadManager.part(id))
            main { DownloadManager.shared.saved(id, file: name, bytes: bytes) }
        } catch {
            main { DownloadManager.shared.failed(id, task: nil, error: error, resumeData: nil) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = DownloadLabel(task.taskDescription)?.id else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let taskId = task.taskIdentifier
        main { DownloadManager.shared.failed(id, task: taskId, error: error, resumeData: resume) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        main { DownloadManager.shared.finishedEvents() }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Wakes the download list at launch and takes iOS's call when downloads
/// finished while the app was not running.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = DownloadManager.shared
        LiveDownloads.shared.watchBackground()
        return true
    }

    /// Full screen from the player's button holds the screen sideways (and
    /// leaving it holds it upright) until the phone itself is turned that way.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { ScreenTurn.mask }
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        log("iOS разбудил приложение: скачивания закончились")
        DownloadManager.shared.backgroundCompletion = completionHandler
    }
}
