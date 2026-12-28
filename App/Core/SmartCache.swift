import Foundation
import Network
import UIKit

/// «Умное воспроизведение»: while an episode plays, the next ones are
/// downloaded to the phone one after another, in the dub and quality the
/// player would pick for them, so they start at once, skip at once and
/// never freeze on a slow server.
///
/// The files live in a cache of their own (not «Скачанное»), up to a size
/// set in Settings; the oldest go first. A watched episode leaves the cache
/// once it is off the screen (and the ones before it go too); its watched
/// mark moves the window on to the episodes after the next one. One never
/// opened goes after a week.
@MainActor
@Observable
final class SmartCache {
    static let shared = SmartCache()

    struct Entry: Codable, Identifiable {
        /// The episode's id: one file per episode.
        let id: Int
        let translationId: Int
        let quality: Int
        let slug: String
        let animeTitle: String
        let episodeNumber: String
        let team: String
        let file: String
        var size: Int64
        var received: Int64
        var complete: Bool
        let added: Date
        var lastUsed: Date
        var playedAt: Date?
        /// Seen to its watched mark: goes once it is off the screen.
        var watchedAt: Date?
        /// The dub as the site gave it, to play without internet (nil: kept
        /// before 2.57.8).
        var translation: Translation?
        /// The marks found ahead, and the version of the sound search that did.
        var skips: [SkipSegment]?
        var skipsBy: Int?
        /// Everything was read when they were found, and when.
        var skipsFull: Bool?
        var skipsAt: Date?
        /// Kodik: the quality set in Settings it was picked by (its own
        /// list of qualities isn't known without asking).
        var limit: Int?
    }

    enum Key {
        static let enabled = "smartPlayback"
        static let cellular = "smartPlaybackCellular"
        static let limitGB = "smartPlaybackLimitGB"
        static let ahead = "smartPlaybackAhead"
    }

    static var enabled: Bool { UserDefaults.standard.object(forKey: Key.enabled) as? Bool ?? true }
    static var cellular: Bool { UserDefaults.standard.object(forKey: Key.cellular) as? Bool ?? true }
    static var limitGB: Double { UserDefaults.standard.object(forKey: Key.limitGB) as? Double ?? 5 }
    static var ahead: Int { UserDefaults.standard.object(forKey: Key.ahead) as? Int ?? 2 }
    /// Episode frames have their own room inside the cache size.
    static var limitBytes: Int64 { max(Int64(limitGB * 1_000_000_000) - Int64(EpisodeThumbnails.limit), 0) }

    private(set) var entries: [Int: Entry] = [:]
    /// The titles' covers and episode lists, to open them without internet.
    private(set) var titles: [String: DownloadTitle] = [:]
    /// The episode being downloaded now and its share done.
    private(set) var active: (id: Int, fraction: Double)?
    /// Why nothing is downloaded now, for the settings page.
    private(set) var pauseReason: String?

    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var workerId = UUID()
    @ObservationIgnored private var fetcher: (any CacheFetch)?
    @ObservationIgnored private var expensive = false
    @ObservationIgnored private var constrained = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    /// The episode on screen is seen to its watched mark: the rest of its
    /// file is not waited for.
    @ObservationIgnored private var currentWatched = false

    struct Job: Equatable {
        let anime: Anime
        let episode: Episode
    }

    private init() {
        load()
        let m = NWPathMonitor()
        m.pathUpdateHandler = { path in
            let exp = path.isExpensive, con = path.isConstrained
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SmartCache.shared.expensive = exp
                    SmartCache.shared.constrained = con
                }
            }
        }
        m.start(queue: DispatchQueue(label: "smart-cache-net"))
        monitor = m
        cleanUp()
        #if DEBUG
        seedForTests()
        #endif
    }

    #if DEBUG
    /// UI tests, «-UITestCache YES»: «Чёрный клевер 2» (the fixtures' episodes) has episode 1 in the
    /// cache and episode 2 coming at 42 %. Kept in memory only.
    private func seedForTests() {
        guard UserDefaults.standard.bool(forKey: "UITestCache") else { return }
        func entry(_ id: Int, _ n: String, received: Int64, complete: Bool) -> Entry {
            Entry(id: id, translationId: 1, quality: 1080, slug: "26289--black-clover-2nd-season-anime",
                  animeTitle: "Чёрный клевер 2", episodeNumber: n, team: "AniLibria", file: "test-\(id).mp4",
                  size: 812_000_000, received: received, complete: complete,
                  added: Date(timeIntervalSinceNow: Double(id - 146_857)), lastUsed: Date())
        }
        entries = [143_259: entry(143_259, "1", received: 812_000_000, complete: true),
                   146_857: entry(146_857, "2", received: 341_000_000, complete: false)]
        active = (146_857, 0.42)
        // Episode 1 has a real file, half a minute long; offline or slow, it is
        // also the one to go on with in «Продолжить просмотр».
        guard let video = Bundle.main.url(forResource: "api_saved", withExtension: "mp4") else { return }
        let to = Self.folder().appendingPathComponent("test-143259.mp4")
        try? FileManager.default.removeItem(at: to)
        try? FileManager.default.copyItem(at: video, to: to)
        // Watched by the test before: the feed would get it ready and it would show as opened.
        Store.shared.removeHistory("26289--black-clover-2nd-season-anime")
        guard API.offline || ProcessInfo.processInfo.arguments.contains("-UITestSlowEpisodes"),
              let list = Bundle.main.url(forResource: "api_episodes_26289--black-clover-2nd-season-anime", withExtension: "json")
                .flatMap({ try? Data(contentsOf: $0) }).flatMap({ try? JSON.parse($0).data }) else { return }
        let episodes = list.array.enumerated().compactMap { Episode($0.element, index: $0.offset) }
        guard let first = episodes.first(where: { $0.id == 143_259 }) else { return }
        let anime = Anime(slug: "26289--black-clover-2nd-season-anime", title: "Чёрный клевер 2", cover: nil)
        Store.shared.forget(anime.slug, episodes)
        Store.shared.record(anime: anime, episode: first, position: 3, duration: 30, force: true)
        // Its marks were found ahead.
        if var e = entries[143_259] {
            e.translation = Self.dub(of: e)
            e.skips = [SkipSegment(kind: .opening, from: 12, to: 20, source: "звук")]
            e.skipsBy = SkipDetector.algorithm
            e.skipsFull = true
            e.skipsAt = Date()
            entries[143_259] = e
        }
    }

    /// Unit tests: a whole file in the cache, in memory only.
    func putForTests(_ e: Entry) { entries[e.id] = e }
    func dropForTests(_ id: Int) { remove(id) }
    func fetchForTests(_ anime: Anime, _ e: Episode) async -> Bool? { await fetch(Job(anime: anime, episode: e)) }
    #endif

    // MARK: Questions

    nonisolated static func folder() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SmartPlayback", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The whole file for this episode in this dub and quality, if it is here.
    func file(episode: Int, translation: Int, quality: Int) -> URL? {
        guard let e = entries[episode], e.complete, e.translationId == translation, e.quality == quality else { return nil }
        let url = Self.folder().appendingPathComponent(e.file)
        guard FileManager.default.fileExists(atPath: url.path) else {
            entries[episode] = nil
            save()
            return nil
        }
        return url
    }

    /// What is here of this episode, for «Скачанное» to go on from: the file
    /// and how much of it, from the start.
    func part(episode: Int, translation: Int, quality: Int) -> (file: URL, bytes: Int64, complete: Bool)? {
        guard let e = entries[episode], e.translationId == translation, e.quality == quality else { return nil }
        let url = Self.folder().appendingPathComponent(e.file)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return size > 0 ? (url, size, e.complete) : nil
    }

    /// Any complete file for the episode (for the episode list's mark).
    func has(_ episode: Int) -> Bool { entries[episode]?.complete == true }

    var usedBytes: Int64 { entries.values.reduce(0) { $0 + $1.received } }

    /// A downloaded episode is shown with the downloads only, not here too.
    var sortedEntries: [Entry] {
        entries.values.filter { DownloadManager.shared.local($0.id) == nil }
            .sorted { ($0.slug, $0.added) < ($1.slug, $1.added) }
    }

    /// The episode is downloaded now: the cache's own copy goes, unless it
    /// is the one playing (then at the next start).
    func downloaded(_ id: Int) {
        guard entries[id] != nil, !keep.contains(id) else { return }
        log("Умное воспроизведение: серия скачана, из кэша убрана")
        remove(id)
    }

    // MARK: Without internet

    /// The whole episode is here: the dub and quality it plays in.
    func onPhone(_ id: Int) -> (translation: Translation, quality: Int, animeId: Int?)? {
        guard let e = entries[id], let t = e.translation ?? Self.dub(of: e),
              file(episode: id, translation: e.translationId, quality: e.quality) != nil else { return nil }
        return (t, e.quality, titles[e.slug]?.animeId)
    }

    /// Whole here, in the dub and quality the player would pick now.
    func startsAtOnce(_ id: Int) -> Bool {
        guard let slug = entries[id]?.slug, let c = onPhone(id) else { return false }
        let picked = [Store.shared.teams[slug]?.teamId, Store.shared.favorite(for: slug)].compactMap { $0 }.first
        guard picked == nil || picked == c.translation.teamId else { return false }
        if c.translation.isKodik { return kodikQuality(id, c.translation, wanted: nil) != nil }
        return c.translation.pick(Prefs.streamQuality)?.quality == c.quality
    }

    /// The quality of a Kodik episode that is here whole; nil: not here, or
    /// not in the quality wanted (nil: the one set in Settings).
    func kodikQuality(_ id: Int, _ t: Translation, wanted: Int?) -> Int? {
        guard let e = entries[id], file(episode: id, translation: t.id, quality: e.quality) != nil else { return nil }
        if let wanted { return wanted == e.quality ? wanted : nil }
        let limit = Prefs.streamQuality
        return !SiteSync.shared.online || e.limit == limit || e.quality == limit ? e.quality : nil
    }

    /// The same, for the frames.
    func wholeFile(_ id: Int) -> URL? {
        entries[id].flatMap { file(episode: id, translation: $0.translationId, quality: $0.quality) }
    }

    /// A dub kept before 2.57.8, from what the cache knew of it.
    static func dub(of e: Entry) -> Translation? {
        let json: [String: Any] = ["id": e.translationId, "player": "Animelib", "team": ["name": e.team],
                                   "video": ["quality": [["href": "/", "quality": e.quality]]]]
        return (try? JSONSerialization.data(withJSONObject: json)).flatMap { try? JSON.parse($0) }.flatMap(Translation.init)
    }

    /// The title with its cover, for the rows and the player.
    func anime(_ e: Entry) -> Anime {
        titles[e.slug]?.anime ?? DownloadManager.shared.titles[e.slug]?.anime
            ?? Store.shared.lastEntry(e.slug)?.anime ?? Anime(slug: e.slug, title: e.animeTitle, cover: nil)
    }

    /// The title's episodes as they were last known: from the cache or
    /// «Скачанное», or just the ones that are here.
    func knownEpisodes(_ slug: String) -> [Episode] {
        for t in [titles[slug], DownloadManager.shared.titles[slug]] {
            if let list = t?.episodes, !list.isEmpty { return list }
        }
        return Self.episodes(of: entries.values.filter { $0.slug == slug && $0.complete })
    }

    static func episodes(of entries: [Entry]) -> [Episode] {
        entries.compactMap { e -> Episode? in
            let json: [String: Any] = ["id": e.id, "number": e.episodeNumber,
                                       "item_number": Int(Double(e.episodeNumber) ?? 0)]
            return (try? JSONSerialization.data(withJSONObject: json)).flatMap { try? JSON.parse($0) }
                .flatMap { Episode($0, index: 0) }
        }
        .sorted { $0.itemNumber < $1.itemNumber }
    }

    /// The title's episodes from the site; without internet, as last known.
    func episodeList(_ slug: String) async -> [Episode] {
        if SiteSync.shared.online, let list = try? await API.shared.episodes(slug), !list.isEmpty { return list }
        return knownEpisodes(slug)
    }

    // MARK: Skips

    /// The marks found ahead for this episode in this dub.
    func skips(_ episode: Int, _ t: Translation) -> [SkipSegment]? {
        guard let e = entries[episode], e.translationId == t.id, e.skipsBy == SkipDetector.algorithm else { return nil }
        return e.skips
    }

    /// «Пересчитать»: the marks kept with the file are found anew.
    func forgetSkips(_ episode: Int) {
        guard entries[episode]?.skips != nil else { return }
        entries[episode]?.skipsBy = nil
        save()
    }

    /// Its kept marks are to be looked for again (see `SkipsAhead.stale`).
    func skipsStale(_ episode: Int) -> Bool {
        guard let e = entries[episode] else { return false }
        return SkipsAhead.stale(e.skips, by: e.skipsBy, full: e.skipsFull, at: e.skipsAt)
    }

    @ObservationIgnored private var lookingForSkips: Set<Int> = []

    /// Whole files whose marks weren't looked for yet: found in the
    /// background, while the episode before them plays.
    func findMissingSkips() {
        for e in entries.values where e.complete { findSkips(e.id) }
    }

    private func findSkips(_ id: Int) {
        guard SiteSync.shared.online, !lookingForSkips.contains(id), let e = entries[id],
              SkipsAhead.stale(e.skips, by: e.skipsBy, full: e.skipsFull, at: e.skipsAt),
              let t = e.translation, let file = wholeFile(id) else { return }
        let episodes = knownEpisodes(e.slug)
        guard let episode = episodes.first(where: { $0.id == id }),
              !SkipsAhead.waits(id, in: episodes, coming: Set(queue.map(\.episode.id)).subtracting([id])) else { return }
        lookingForSkips.insert(id)
        let started = Date()
        Task {
            defer { lookingForSkips.remove(id) }
            let (marks, complete) = await SkipsAhead.find(anime: anime(e), episode: episode, translation: t,
                                                          episodes: episodes, file: file)
            guard var x = entries[id], x.translationId == t.id else { return }
            // Nothing yet and something wasn't read: looked for again later.
            // Kept marks of this search give way only to one that read everything.
            let kept = x.skips != nil && x.skipsBy == SkipDetector.algorithm
            guard kept ? complete : complete || !marks.isEmpty else { return }
            x.skips = marks
            x.skipsBy = SkipDetector.algorithm
            x.skipsFull = complete
            x.skipsAt = Date()
            entries[id] = x
            save()
            log("Серия \(e.episodeNumber) в кэше: метки готовы заранее за \(Int(Date().timeIntervalSince(started))) с — \(marks.isEmpty ? "нет" : SkipDetector.describe(marks))")
        }
    }

    private func remember(_ anime: Anime, animeId: Int?, episodes: [Episode]) {
        let old = titles[anime.slug]
        // Opened from the cache itself, the title may come without its cover.
        let kept = anime.cover == nil ? old?.anime ?? anime : anime
        let id = animeId ?? old?.animeId
        guard old?.anime != kept || old?.animeId != id || old?.episodes != episodes else { return }
        titles[anime.slug] = DownloadTitle(anime: kept, animeId: id, episodes: episodes)
        saveTitles()
    }

    // MARK: Player hooks

    /// The episode now playing came from the cache.
    func markPlayed(_ episode: Int) {
        guard var e = entries[episode], e.complete else { return }
        e.lastUsed = Date()
        if e.playedAt == nil { e.playedAt = Date() }
        entries[episode] = e
        save()
    }

    /// The player is waiting for data: the cache pauses for a while so the
    /// episode on screen gets the whole connection.
    func yieldToPlayer() {
        guard let fetcher, !fetcher.isSuspended else { return }
        fetcher.suspend()
        log("Умное воспроизведение: плеер ждёт данных, загрузка наперёд на паузе")
    }

    /// Tells how much the player has ahead and whether it is short of data;
    /// set by the player, nil when no episode is on.
    @ObservationIgnored var playerNeed: (@MainActor () -> (ahead: Double, short: Bool))?

    /// The loads that wait for the player.
    @ObservationIgnored private var gated: [ObjectIdentifier: any PausableFetch] = [:]

    /// An episode is being opened: every load stops now, not at its next
    /// look at the player, and goes on once the video runs with some ahead.
    func playerOpens() {
        let running = gated.values.filter { !$0.isSuspended }
        guard !running.isEmpty else { return }
        running.forEach { $0.suspend() }
        log("Открывается серия: фоновые загрузки на паузе (\(running.count))")
    }

    /// While a file comes, the player goes first: the download pauses when
    /// the player has less than 12 s ahead (or waits) and goes on once it
    /// has 20 s again. Both share one connection to the internet.
    private func gate(_ f: any CacheFetch) {
        gate(f, while: { [weak self] in self?.fetcher === f })
    }

    /// The same for an episode of «Скачанное».
    func gate(_ f: any PausableFetch, while running: @escaping @MainActor () -> Bool) {
        gated[ObjectIdentifier(f)] = f
        Task { @MainActor [weak self] in
            defer { self?.gated[ObjectIdentifier(f)] = nil }
            var pausedAt: Date?
            while let self, running() {
                if let need = self.playerNeed?() {
                    if need.short, !f.isSuspended {
                        f.suspend()
                        pausedAt = Date()
                    } else if !need.short, need.ahead >= 20, f.isSuspended {
                        f.resume()
                        if let p = pausedAt, Date().timeIntervalSince(p) > 5 {
                            log("Умное воспроизведение: у плеера снова запас \(Int(need.ahead)) с, качаю дальше")
                        }
                        pausedAt = nil
                    }
                } else if f.isSuspended {
                    f.resume()
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Reading sound for the skips waits, by the same measure, while the
    /// player is short of data.
    func playerFirst() async {
        guard playerNeed?().short == true else { return }
        while let need = playerNeed?(), need.short || need.ahead < 20, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    /// An episode started: the next ones of the same title are lined up
    /// (and only them: what was queued for another title is dropped).
    /// `playing`: the episode on screen when the window is moved on from
    /// its watched mark (`current` is then the one after it).
    func plan(anime: Anime, animeId: Int? = nil, episodes: [Episode], current: Episode, playing: Int? = nil) {
        guard Self.enabled, let i = episodes.firstIndex(of: current) else { return }
        remember(anime, animeId: animeId, episodes: episodes)
        if playing == nil {
            currentWatched = false
            // Not finished in time: the player streams it now, the part goes.
            if let e = entries[current.id], !e.complete {
                if active?.id == current.id { fetcher?.cancel() }
                remove(current.id)
            }
        }
        let next = episodes.dropFirst(i + 1).prefix(Self.ahead)
        let jobs = next.map { Job(anime: anime, episode: $0) }
            .filter { DownloadManager.shared.local($0.episode.id) == nil }
        // Kept: the files of the episodes just lined up and the current one.
        keep = Set(next.map(\.id) + [current.id] + (playing.map { [$0] } ?? []))
        dropWatched(slug: anime.slug, before: i, of: episodes, except: keep)
        // Unfinished files no longer lined up are of no use: they go now.
        for e in entries.values where !e.complete && !keep.contains(e.id) {
            if active?.id == e.id { fetcher?.cancel() }
            remove(e.id)
        }
        if jobs != queue {
            queue = jobs
            if let a = active, !keep.contains(a.id) { fetcher?.cancel() }
        }
        findMissingSkips()
        guard !jobs.isEmpty else { return }
        startWorker()
    }

    /// The episode on screen reached its watched mark: it goes once it is
    /// off the screen, and the window moves on past the next episode.
    func watched(anime: Anime, episodes: [Episode], episode: Episode) {
        if var e = entries[episode.id], e.watchedAt == nil {
            e.watchedAt = Date()
            entries[episode.id] = e
            save()
        }
        currentWatched = true
        guard Self.enabled, let i = episodes.firstIndex(of: episode), i + 1 < episodes.count else { return }
        log("Умное воспроизведение: серия \(episode.number) просмотрена, качаю наперёд дальше")
        plan(anime: anime, episodes: episodes, current: episodes[i + 1], playing: episode.id)
    }

    /// The player closed: what was watched in it goes now.
    func playerClosed() {
        currentWatched = false
        for e in entries.values where e.watchedAt != nil && e.id != active?.id {
            log("Умное воспроизведение: удалил просмотренную серию \(e.episodeNumber) «\(e.animeTitle)»")
            remove(e.id)
        }
    }

    /// Episodes of the title before `index` (watched or passed over) and any
    /// watched one leave the cache; `except` stays.
    private func dropWatched(slug: String, before index: Int, of episodes: [Episode], except: Set<Int>) {
        let earlier = Set(episodes.prefix(index).map(\.id))
        for e in entries.values where !except.contains(e.id) && e.id != active?.id
            && ((e.slug == slug && earlier.contains(e.id)) || e.watchedAt != nil) {
            log("Умное воспроизведение: удалил просмотренную серию \(e.episodeNumber) «\(e.animeTitle)»")
            remove(e.id)
        }
    }

    /// Settings changed or the user stopped it: nothing more is fetched.
    func stopAll() {
        queue = []
        worker?.cancel()
        worker = nil
        fetcher?.cancel()
        active = nil
    }

    func clear() {
        stopAll()
        for e in entries.values {
            try? FileManager.default.removeItem(at: Self.folder().appendingPathComponent(e.file))
        }
        entries = [:]
        save()
        log("Умное воспроизведение: кэш очищен")
    }

    func remove(_ id: Int) {
        guard let e = entries[id] else { return }
        if active?.id == id { fetcher?.cancel() }
        try? FileManager.default.removeItem(at: Self.folder().appendingPathComponent(e.file))
        entries[id] = nil
        save()
    }

    /// The limit was lowered: the oldest files go now.
    func applyLimit() {
        evict(toFit: 0)
    }

    @ObservationIgnored private var keep: Set<Int> = []

    // MARK: The worker

    /// One episode at a time, in order.
    private func startWorker() {
        guard worker == nil else { return }
        let me = UUID()
        workerId = me
        worker = Task { @MainActor [weak self] in
            // The episode on screen starts first.
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            while let self, !Task.isCancelled, let job = self.queue.first {
                if let why = self.blocked() {
                    if self.pauseReason != why {
                        self.pauseReason = why
                        log("Умное воспроизведение: жду — \(why)")
                    }
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    continue
                }
                self.pauseReason = nil
                let result = await self.fetch(job)
                guard !Task.isCancelled else { break }
                switch result {
                case .some(true):
                    self.queue.removeAll { $0 == job }
                    self.findMissingSkips()
                case .some(false):
                    // Failed for good: on to the next one.
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    self.queue.removeAll { $0 == job }
                    self.findMissingSkips()
                case .none:
                    // Paused (the player needed the connection, or the
                    // queue changed): the same or the new first job again.
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            guard let self, self.workerId == me else { return }
            self.worker = nil
            self.active = nil
        }
    }

    private func blocked() -> String? {
        if !Self.enabled { return "выключено" }
        if !SiteSync.shared.online { return "нет интернета" }
        if expensive && !Self.cellular { return "мобильный интернет выключен в настройках" }
        if constrained { return "включён режим экономии трафика" }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "включён режим энергосбережения" }
        if freeSpace() < 2_000_000_000 { return "на телефоне мало места" }
        if StreamCache.filling && !currentWatched { return "сначала докачиваю текущую серию" }
        return nil
    }

    /// Whether the episode on screen may go through the cache (and be
    /// fetched whole): the same rules as for the episodes ahead.
    var streamAllowed: Bool {
        Self.enabled && SiteSync.shared.online && !(expensive && !Self.cellular) && !constrained
            && !ProcessInfo.processInfo.isLowPowerModeEnabled && freeSpace() >= 2_000_000_000
    }

    var whyNoStream: String {
        if !Self.enabled { return "умное воспроизведение выключено" }
        if !SiteSync.shared.online { return "нет интернета" }
        if expensive && !Self.cellular { return "мобильный интернет" }
        if constrained { return "экономия трафика" }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "энергосбережение" }
        if freeSpace() < 2_000_000_000 { return "мало места" }
        return "?"
    }

    /// The episode on screen was fetched whole: it joins the cache, as
    /// watched (it goes a day later).
    func registerStream(_ m: StreamMeta, file name: String, size: Int64) {
        guard Self.enabled else {
            try? FileManager.default.removeItem(at: Self.folder().appendingPathComponent(name))
            return
        }
        if let old = entries[m.episodeId], old.file != name { remove(m.episodeId) }
        entries[m.episodeId] = Entry(
            id: m.episodeId, translationId: m.translationId, quality: m.quality, slug: m.slug,
            animeTitle: m.animeTitle, episodeNumber: m.episodeNumber, team: m.team, file: name,
            size: size, received: size, complete: true, added: Date(), lastUsed: Date(), playedAt: Date(),
            translation: m.translation, limit: Prefs.streamQuality)
        keep.insert(m.episodeId)
        save()
        evict(toFit: 0)
        Task { await SkipDetector.shared.onPhone(m.episodeId) }
        findSkips(m.episodeId)
    }

    private func freeSpace() -> Int64 {
        let v = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? .max
    }

    /// True: here in full (or nothing to fetch); false: failed for good;
    /// nil: stopped on purpose, to be taken up again.
    private func fetch(_ job: Job) async -> Bool? {
        let ep = job.episode
        // Saved to «Скачанное» already, or on its way there.
        if let d = DownloadManager.shared.item(ep.id), d.state != .failed { return true }
        guard let r = try? await SitePriority.background({ try await API.shared.episode(ep.id) }) else { return false }
        let list = TranslationPicker.sorted(r.translations, slug: job.anime.slug)
        guard let t = TranslationPicker.choose(list, slug: job.anime.slug), t.isSupported else {
            log("Умное воспроизведение: серия \(ep.number) — нет видео, пропускаю")
            return true
        }
        let limit = Prefs.streamQuality
        if t.isKodik, kodikQuality(ep.id, t, wanted: nil) != nil { return true }
        guard t.isKodik || t.pick(limit) != nil else { return true }
        guard let (quality, urls) = await DownloadManager.source(t, quality: limit), !urls.isEmpty else {
            if t.isKodik { log("Умное воспроизведение: Kodik не дал файл серии \(ep.number)") }
            return !t.isKodik
        }
        if file(episode: ep.id, translation: t.id, quality: quality) != nil {
            entries[ep.id]?.limit = limit
            return true
        }
        // Another dub or quality was saved before: it is replaced.
        if let old = entries[ep.id], old.translationId != t.id || old.quality != quality { remove(ep.id) }
        let name = "\(ep.id)-\(t.id)-\(quality).mp4"
        var entry = entries[ep.id] ?? Entry(
            id: ep.id, translationId: t.id, quality: quality, slug: job.anime.slug,
            animeTitle: job.anime.title, episodeNumber: ep.number, team: t.team, file: name,
            size: 0, received: 0, complete: false, added: Date(), lastUsed: Date(), playedAt: nil)
        let url = Self.folder().appendingPathComponent(name)
        // What is on disk counts, whatever the index says.
        let have = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        entry.received = have
        entry.translation = t
        entry.limit = limit
        entries[ep.id] = entry
        // In the index at once: an unfinished file survives a restart.
        save()
        log("Умное воспроизведение: качаю наперёд серию \(ep.number) (\(t.team), \(quality)p\(t.isKodik ? ", Kodik" : ""))\(have > 0 ? ", продолжаю с \(ByteText.string(have))" : "")")
        let started = Date()
        let startBytes = have

        // Each server up to 3 times (a dropped connection goes on from the
        // byte it stopped at), then the next one.
        let tries = t.isKodik ? [urls[0], urls[0], urls[0]] : urls.flatMap { [$0, $0, $0] }
        for (n, first) in tries.enumerated() {
            if Task.isCancelled { return nil }
            var src = first
            // Kodik's address lives a few hours: a new one for every try.
            if t.isKodik, n > 0 {
                log("Умное воспроизведение: прошу у Kodik новую ссылку на серию \(ep.number)")
                guard let again = await DownloadManager.source(t, quality: quality, fresh: true),
                      again.quality == quality, let new = again.urls.first else { return false }
                src = new
            }
            let from = entries[ep.id]?.received ?? entry.received
            // Kodik gives each connection little: several at once.
            let f: any CacheFetch = t.isKodik
                ? PartsFetcher(kodik: src, file: url, from: from, headers: VideoWarmup.headers)
                : RangeFetcher(url: src, file: url, from: from, headers: VideoWarmup.headers)
            fetcher = f
            active = (ep.id, 0)
            gate(f)
            let outcome = await f.run { [weak self] got, total in
                guard let self, var e = self.entries[ep.id] else { return }
                e.received = got
                if total > 0 { e.size = total }
                self.entries[ep.id] = e
                self.active = (ep.id, total > 0 ? Double(got) / Double(total) : 0)
                // Room for the rest of the file is made early.
                if total > 0 { self.evict(toFit: total - got) }
            }
            fetcher = nil
            active = nil
            guard var e = entries[ep.id] else { return nil }
            switch outcome {
            case .done(let total):
                e.size = total
                e.received = total
                e.complete = true
                entries[ep.id] = e
                save()
                let secs = Date().timeIntervalSince(started)
                log("Умное воспроизведение: серия \(ep.number) готова — \(ByteText.string(total - startBytes)) за \(Int(secs)) с (\(src.host ?? "?"))")
                evict(toFit: 0)
                Task { await SkipDetector.shared.onPhone(ep.id) }
                findSkips(ep.id)
                return true
            case .tooBig:
                log("Умное воспроизведение: серия \(ep.number) больше лимита кэша, пропускаю")
                remove(ep.id)
                return true
            case .cancelled:
                save()
                return nil
            case .failed(let why):
                save()
                log("Умное воспроизведение: \(src.host ?? "?") оборвал серию \(ep.number) (\(why)), пробую ещё")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
        }
        return false
    }

    // MARK: Room

    /// Removes the oldest files until everything fits under the limit
    /// with `extra` bytes to spare; files of the episodes lined up stay.
    private func evict(toFit extra: Int64) {
        var used = usedBytes
        let limit = Self.limitBytes
        guard used + extra > limit else { return }
        let old = entries.values
            .filter { !keep.contains($0.id) && $0.id != active?.id }
            .sorted { $0.lastUsed < $1.lastUsed }
        for e in old where used + extra > limit {
            remove(e.id)
            used -= e.received
            log("Умное воспроизведение: место в кэше — удалил серию \(e.episodeNumber) «\(e.animeTitle)»")
        }
        // Still too much: the queue stops at what fits.
        if used + extra > limit, let f = fetcher {
            log("Умное воспроизведение: лимит кэша заполнен, дальше не качаю")
            queue = []
            f.cancel()
        }
    }

    /// At launch: watched (to its mark, or opened a day ago), never opened
    /// for a week, or unfinished for a week — removed; files not in the
    /// index too.
    private func cleanUp() {
        let now = Date()
        for e in entries.values {
            let watchedLongAgo = e.playedAt.map { now.timeIntervalSince($0) > 86_400 } ?? false
            let stale = now.timeIntervalSince(e.lastUsed) > 7 * 86_400
            let saved = DownloadManager.shared.local(e.id) != nil
            if e.watchedAt != nil || watchedLongAgo || stale || saved { remove(e.id) }
        }
        let slugs = Set(entries.values.map(\.slug))
        if titles.keys.contains(where: { !slugs.contains($0) }) {
            titles = titles.filter { slugs.contains($0.key) }
            saveTitles()
        }
        let known = Set(entries.values.map(\.file) + [Self.titlesFile])
        let dir = Self.folder()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where !known.contains(name) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        evict(toFit: 0)
    }

    // MARK: Saving

    private static let indexKey = "smartPlaybackIndex"

    private static let titlesFile = "titles.json"

    private func saveTitles() {
        try? JSONEncoder().encode(titles).write(to: Self.folder().appendingPathComponent(Self.titlesFile), options: .atomic)
    }

    private func load() {
        if let d = try? Data(contentsOf: Self.folder().appendingPathComponent(Self.titlesFile)),
           let kept = try? JSONDecoder().decode([String: DownloadTitle].self, from: d) { titles = kept }
        guard let d = UserDefaults.standard.data(forKey: Self.indexKey),
              let list = try? JSONDecoder().decode([Entry].self, from: d) else { return }
        entries = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(entries.values)), forKey: Self.indexKey)
    }
}

/// What «Умное воспроизведение» downloads with.
@MainActor
protocol CacheFetch: PausableFetch {
    func cancel()
    func run(progress: @escaping @MainActor (Int64, Int64) -> Void) async -> RangeFetcher.Outcome
}

extension PartsFetcher: CacheFetch {}
extension RangeFetcher: CacheFetch {}

/// Downloads a file from a byte onwards into a file on disk, writing each
/// piece as it comes (no whole file in memory), so a stop is resumed later.
final class RangeFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Outcome { case done(Int64), cancelled, failed(String), tooBig }

    private let url: URL
    private let file: URL
    private let from: Int64
    private let headers: [String: String]
    private var handle: FileHandle?
    private var got: Int64 = 0
    private var total: Int64 = 0
    private var lastReport = Date.distantPast
    private var progress: (@MainActor (Int64, Int64) -> Void)?
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var session: URLSession?
    private var cancelledByUs = false
    private var failure: String?
    private let lock = NSLock()

    init(url: URL, file: URL, from: Int64, headers: [String: String]) {
        self.url = url
        self.file = file
        self.from = from
        self.headers = headers
        self.got = from
    }

    func run(progress: @escaping @MainActor (Int64, Int64) -> Void) async -> Outcome {
        self.progress = progress
        return await withCheckedContinuation { c in
            lock.lock()
            continuation = c
            lock.unlock()
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil)
            }
            handle = try? FileHandle(forWritingTo: file)
            _ = try? handle?.seekToEnd()
            let cfg = URLSessionConfiguration.default
            // Long: a paused transfer sends nothing for a while.
            cfg.timeoutIntervalForRequest = 180
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.urlCache = nil
            let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            session = s
            var req = URLRequest(url: url)
            req.setValue("bytes=\(from)-", forHTTPHeaderField: "Range")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let t = s.dataTask(with: req)
            task = t
            t.resume()
        }
    }

    func cancel() {
        lock.lock()
        cancelledByUs = true
        lock.unlock()
        session?.invalidateAndCancel()
    }

    private var task: URLSessionDataTask?
    private(set) var isSuspended = false

    /// Stops reading (the server waits; nothing is lost).
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        task?.suspend()
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        task?.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        if http.statusCode == 206 {
            let range = http.value(forHTTPHeaderField: "Content-Range") ?? ""
            total = range.split(separator: "/").last.flatMap { Int64($0) } ?? 0
        } else if http.statusCode == 200 {
            // The server ignored the range: the file is written from the start.
            total = http.expectedContentLength
            try? handle?.truncate(atOffset: 0)
            got = 0
        } else if http.statusCode == 416, from > 0 {
            // Asked past the end: the file is already whole.
            total = from
            completionHandler(.cancel)
            return
        } else {
            failure = "HTTP \(http.statusCode)"
            return completionHandler(.cancel)
        }
        if total > SmartCacheLimit.bytes {
            failure = "too big"
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // No room, or no file: `write(_:)` would crash the app instead.
        do {
            guard let handle else { throw CocoaError(.fileNoSuchFile) }
            try handle.write(contentsOf: data)
        } catch {
            failure = "файл не записался: \(error.localizedDescription)"
            dataTask.cancel()
            return
        }
        got += Int64(data.count)
        if Date().timeIntervalSince(lastReport) > 1 {
            lastReport = Date()
            let g = got, t = total, p = progress
            Task { @MainActor in p?(g, t) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        session.finishTasksAndInvalidate()
        lock.lock()
        let c = continuation
        continuation = nil
        let byUs = cancelledByUs
        lock.unlock()
        let g = got, t = total, p = progress
        Task { @MainActor in p?(g, t) }
        let outcome: Outcome
        if failure == "too big" {
            outcome = .tooBig
        } else if t > 0 && g >= t {
            outcome = .done(t)
        } else if byUs {
            outcome = .cancelled
        } else if let failure {
            outcome = .failed(failure)
        } else {
            outcome = .failed(error?.localizedDescription ?? "оборвалось на \(ByteText.string(g))")
        }
        c?.resume(returning: outcome)
    }
}

extension RangeFetcher: PausableFetch {}

/// The cache limit, readable off the main thread.
enum SmartCacheLimit {
    static var bytes: Int64 {
        let gb = UserDefaults.standard.object(forKey: SmartCache.Key.limitGB) as? Double ?? 5
        return Int64(gb * 1_000_000_000)
    }
}
