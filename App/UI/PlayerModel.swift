import AVFoundation
import AVKit
import Foundation
import Observation

@MainActor
@Observable
final class PlayerModel {
    enum Mode: Equatable {
        case loading
        case native
        case kodik(URL)
        case message(String)
    }

    let anime: Anime
    let episodes: [Episode]
    private(set) var episode: Episode
    private(set) var translations: [Translation] = []
    private(set) var current: Translation?
    private(set) var quality: Int?
    /// The qualities Kodik gave for the episode playing from it.
    private(set) var kodikQualities: [Int] = []
    /// What the quality button offers for the current dub.
    var qualityChoices: [Int] {
        guard let t = current else { return [] }
        return t.isKodik ? kodikQualities : t.qualities.map(\.quality)
    }
    private(set) var mode: Mode = .loading
    private(set) var subtitleText: String?
    /// Parts to skip: the site's marks, else what was found by sound.
    private(set) var skips: [SkipSegment] = []
    /// The part being played now, for the skip button.
    private(set) var activeSkip: SkipSegment?

    enum SkipStatus: Equatable {
        case none
        case site
        case off
        case single
        case searching
        case found
        case nothing(String)
        case failed(String)
    }

    /// Where the search for openings stands (the details go to the log).
    private(set) var skipStatus: SkipStatus = .none

    /// Subtitles show by themselves when the picked version has them (Settings can turn them off).
    var subtitlesOn: Bool { Prefs.subtitles }
    /// Where this episode started from, for the line under the title.
    private(set) var resumedAt: Double?
    private(set) var resumedFromSite = false

    private(set) var player = AVPlayer()

    /// Picture in picture is running; it may outlive this screen.
    var inPictureInPicture = false
    private var screenClosed = false

    // Playback state, for the episode row.
    private(set) var position: Double = 0
    private(set) var length: Double = 0
    /// Finger position on the scrubber while seeking; isolated here so scrubbing doesn't re-render the whole screen.
    var scrubbing: Double?
    var isScrubbing: Bool { scrubbing != nil }
    private(set) var isPlaying = false
    /// Playing, but waiting for the video to load (the spinner on the video).
    private(set) var isWaiting = false
    /// Speed from the «⋯» menu; kept for the next episodes of this launch.
    private(set) var speed: Float = 1
    /// A short note shown over the player, e.g. when Kodik failed and another dub was picked.
    private(set) var notice: String?

    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var externalObservation: NSKeyValueObservation?
    /// Where Kodik should start, sent once its player reports a duration.
    @ObservationIgnored var kodikResume: Double?
    @ObservationIgnored private var kodikPosition: Double = 0
    @ObservationIgnored private var kodikLength: Double = 0
    /// Kodik's files didn't open for this episode: its web player instead.
    @ObservationIgnored private var kodikWebOnly = false

    private var cues: [SubtitleCue] = []
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    @ObservationIgnored private var stallWatch: Task<Void, Never>?
    /// Reopenings after a stall in this episode; the second one tries another server.
    @ObservationIgnored private var stallReopens = 0
    private var candidates: [URL] = []
    private var candidateIndex = 0
    /// Rounds over all servers again after the network dropped (walking,
    /// a change of cell); reset as each video opens.
    private var networkRetries = 0
    /// Skip targets whose stretch of the file was already asked for.
    @ObservationIgnored private var warmedSpots: Set<Int> = []
    /// The last server failure was the connection, not the file.
    private var networkFailed = false
    @ObservationIgnored private var candidateStarted = Date()
    /// The download being played, when the episode is on the phone.
    private(set) var offlineItem: DownloadItem?
    private var pendingSeek: Double?
    @ObservationIgnored private var settledAt: Date?
    @ObservationIgnored private var openedAt = Date()
    /// Set until the picture first moves, for the timing line in the log.
    @ObservationIgnored private var waitingFirstFrame = false
    private(set) var animeId: Int?
    private var markedViewed: Set<Int> = []
    /// Skipped by itself once per episode; seeking back in plays it.
    private var autoSkipped: Set<SkipSegment> = []
    private var loadToken = UUID()
    private var lastRecord = Date.distantPast
    private var lastSave = Date.distantPast
    private var started = false
    var isStarted: Bool { started }
    /// The first episode was unmarked by hand at this spot: the title stays
    /// not begun until it is watched on for a while (30 s), so the player
    /// left open or closed right away doesn't put it back in «Продолжить».
    @ObservationIgnored private var notBegunAt: Double?
    /// Off while the player is only made ready ahead of time (or kept after
    /// closing): it then loads and seeks but stays paused and records nothing.
    @ObservationIgnored private var autoplay = true
    /// Made ready ahead of time and not shown yet.
    @ObservationIgnored private(set) var isPrepared = false
    @ObservationIgnored private var audioActive = false
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var seekTarget: Double?
    /// Where a jump or seek was aimed. The player lands on the keyframe
    /// before it (up to a second or two early); the line stays at the aim
    /// until the video catches up, so it never springs back.
    @ObservationIgnored private var heldAim: (at: Double, since: Date)?
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var jumpTask: Task<Void, Never>?
    @ObservationIgnored private var seekBufferTask: Task<Void, Never>?
    @ObservationIgnored private var lastTickTime: Double = -1
    /// Set by the «Просмотрено» button for this episode; nil goes by the record.
    private(set) var manualWatched: Bool?
    /// An episode behind the one the title is up to (watched again, or
    /// skipped then): its
    /// spot is kept for it, but the site, the title's «Продолжить» and Kiku
    /// stay where they are. Worked out at the first save of the episode.
    @ObservationIgnored private var rewatching: Bool?

    init(anime: Anime, episodes: [Episode], episode: Episode) {
        self.anime = anime
        self.episodes = episodes
        self.episode = episode
    }

    var index: Int? { episodes.firstIndex(of: episode) }
    var previous: Episode? { index.flatMap { $0 > 0 ? episodes[$0 - 1] : nil } }
    var next: Episode? { index.flatMap { $0 + 1 < episodes.count ? episodes[$0 + 1] : nil } }

    var nativeTranslations: [Translation] { translations.filter(\.isNative) }
    var kodikTranslations: [Translation] { translations.filter(\.isKodik) }

    // MARK: Lifecycle

    func start(autoplay: Bool = true) async {
        guard !started else { return }
        started = true
        self.autoplay = autoplay
        isPrepared = !autoplay
        if autoplay { activateAudio() }
        observe(player)
        // Started without waiting for a buffer, the player pauses itself
        // when the data runs out; it is told to wait and go on instead.
        stallObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main
        ) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, self.autoplay, item === self.player.currentItem else { return }
                log("Видео остановилось, ждёт данных: продолжаю, как только догрузится (\(self.bufferState()))")
                self.player.automaticallyWaitsToMinimizeStalling = true
                self.player.play()
                self.watchStall()
                SmartCache.shared.yieldToPlayer()
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.didEnd(item) }
        }
        // The site's spot and the episode's videos are fetched side by side.
        let slug = anime.slug
        let site = Task { await SiteSync.shared.refreshIfStale(slug) }
        await load(episode, resume: true, waitFor: site)
    }

    /// The time, play state and AirPlay of this player are followed.
    private func observe(_ player: AVPlayer) {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        rateObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                let playing = status != .paused
                if self.isPlaying && !playing { self.record(force: true) }
                self.isPlaying = playing
                self.isWaiting = status == .waitingToPlayAtSpecifiedRate
                SystemNowPlaying.shared.refresh()
            }
        }
        externalObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] p, _ in
            let on = p.isExternalPlaybackActive
            log(on ? "AirPlay: видео идёт на другом устройстве" : "AirPlay: видео снова на этом устройстве")
            Task { @MainActor in self?.airPlayChanged(on) }
        }
    }

    private func airPlayChanged(_ on: Bool) {
        guard on, mode == .native, StreamCache.isStream(player.currentItem?.asset),
              candidateIndex < candidates.count else { return }
        log("AirPlay: открываю серию напрямую с сервера")
        forceDirect = true
        pendingSeek = currentTime
        settledAt = nil
        startCandidate()
    }

    /// The next episode was read ahead by a player of its own: it takes over
    /// (a read item can't move to another player), the old one is let go.
    private func adopt(_ p: AVPlayer) {
        let old = player
        if let timeObserver { old.removeTimeObserver(timeObserver) }
        timeObserver = nil
        rateObservation = nil
        externalObservation = nil
        old.pause()
        old.replaceCurrentItem(with: nil)
        p.isMuted = old.isMuted
        p.defaultRate = old.defaultRate
        p.allowsExternalPlayback = old.allowsExternalPlayback
        player = p
        observe(p)
    }

    private func activateAudio() {
        guard !audioActive else { return }
        audioActive = true
        do {
            // Plain playback, not «movie» mode: that mode lets iOS turn the
            // stereo track into spatial sound with head tracking on AirPods.
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            log("Аудиосессия: \(error.localizedDescription)")
        }
    }

    /// A player made ready ahead of time (or kept after closing) is shown:
    /// it plays from where it already stands.
    func activate() {
        let wasReady = settledAt != nil
        autoplay = true
        isPrepared = false
        activateAudio()
        openedAt = Date()
        trace("готовый плеер: запуск (\(wasReady ? "готов" : "ещё грузится"))")
        // Something went wrong while it waited: a plain load, as for a new player.
        let failed = player.currentItem?.status == .failed
        if case .message = mode { return reloadFresh("заранее не получилось") }
        if mode == .native, player.currentItem == nil || failed { return reloadFresh("видео не открылось") }
        let ahead = player.currentItem.map(VideoWarmup.buffered) ?? 0
        if wasReady { StreamCache.activate(player.currentItem?.asset) }
        log(wasReady ? "Серия была готова заранее (в буфере \(String(format: "%.1f", ahead)) с), запускаю" : "Серия готовилась заранее, догружаю")
        guard mode == .native, player.currentItem != nil else { return }
        waitingFirstFrame = true
        lastTickTime = currentTime
        // Still opening or seeking: it starts by itself once that is done.
        // Ready: at once, with what is buffered, without waiting for a long
        // buffer first (it waited 5 s that way); normal buffering after.
        if wasReady, let item = player.currentItem {
            item.preferredForwardBufferDuration = 8
            // Without anything buffered, playing at once stalls and the
            // player pauses itself: then it waits for the first seconds.
            player.automaticallyWaitsToMinimizeStalling = ahead < 1
            player.playImmediately(atRate: speed)
            afterStart(item)
        } else if pendingSeek == nil && !seeking {
            player.play()
        }
    }

    private func reloadFresh(_ why: String) {
        log("Готовый заранее плеер не подошёл (\(why)), открываю серию заново")
        Task { await load(episode, resume: true) }
    }

    /// The player was closed: kept paused for a while, so opening the same
    /// episode again starts at once.
    func park() {
        record(force: true)
        Store.shared.persist()
        autoplay = false
        player.pause()
        // Kodik's page is made again when shown: it starts where it stopped.
        if case .kodik = mode { kodikResume = kodikPosition }
    }

    /// The player screen went away. Keep playing while the system full-screen
    /// player or picture in picture shows the video.
    func screenDisappeared() {
        if inPictureInPicture {
            screenClosed = true
            return
        }
        stop()
    }

    func screenAppeared() {
        screenClosed = false
    }

    func pictureInPictureStopped() {
        inPictureInPicture = false
        if screenClosed { stop() }
    }

    var isScreenClosed: Bool { screenClosed }

    func stop() {
        if autoplay { StreamCache.activate(nil) }
        resetSeekState()
        Task { await EpisodeThumbnails.shared.setPaused(false) }
        record(force: true)
        Store.shared.persist()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        stallObserver = nil
        statusObservation = nil
        rateObservation = nil
        externalObservation = nil
        player.replaceCurrentItem(with: nil)
        subtitleText = nil
    }

    // MARK: Episodes

    func load(_ ep: Episode, resume: Bool, waitFor site: Task<Void, Never>? = nil) async {
        openedAt = Date()
        record(force: true)
        Store.shared.persist()
        episode = ep
        DownloadManager.shared.removeWatched()
        notBegunAt = nil
        manualWatched = nil
        rewatching = nil
        mode = .loading
        translations = []
        current = nil
        quality = nil
        cues = []
        setSubtitle(nil)
        resumedAt = nil
        resumedFromSite = false
        skips = []
        setActiveSkip(nil)
        autoSkipped = []
        skipStatus = .none
        statusObservation = nil
        resetSeekState()
        position = 0
        length = 0
        kodikPosition = 0
        kodikLength = 0
        kodikWebOnly = false
        notice = nil
        player.replaceCurrentItem(with: nil)
        offlineItem = nil
        if autoplay { StreamCache.activate(nil) }
        let token = UUID()
        loadToken = token

        // Downloaded: it plays from the phone, with or without internet.
        if let local = DownloadManager.shared.local(ep.id) {
            await playDownloaded(local, episode: ep, resume: resume, site: site, token: token)
            return
        }

        do {
            trace("серия \(ep.number): запрашиваю варианты")
            let r = try await API.shared.episode(ep.id)
            Store.shared.rememberTeams(r.translations)
            if let site {
                // The site's spot is waited for briefly; without it the
                // app's own spot is used.
                if await withTimeout(2, { await site.value }) == nil {
                    log("Сайт не ответил за 2 с, продолжаю по записи приложения")
                }
            }
            guard token == loadToken else { return }
            animeId = r.animeId ?? (anime.id > 0 ? anime.id : nil)
            translations = TranslationPicker.sorted(r.translations)
            let names = Set(r.translations.map(\.player)).sorted().joined(separator: ", ")
            log("Серия \(ep.number): вариантов \(r.translations.count) (\(names)), AnimeLib \(nativeTranslations.count), Kodik \(kodikTranslations.count)")
            guard let t = TranslationPicker.choose(translations, slug: anime.slug) else {
                mode = .message(Auth.shared.isLoggedIn
                    ? "Для этой серии нет видео."
                    : "Видео в плеере AnimeLib доступно после входа в аккаунт.")
                return
            }
            await play(t, at: resumeSpot(ep, resume: resume))
        } catch {
            guard token == loadToken else { return }
            mode = .message(Self.isOffline(error)
                ? "Нет интернета. Без сети открываются только скачанные серии."
                : error.localizedDescription)
        }
    }

    private func resumeSpot(_ ep: Episode, resume: Bool) -> Double? {
        guard resume, let r = SiteSync.shared.resume(slug: anime.slug, episode: ep) else { return nil }
        resumedAt = r.position
        resumedFromSite = r.fromSite
        log("Продолжаю серию \(ep.number) с \(Timecode.display(r.position))\(r.fromSite ? " (с сайта)" : "")")
        return r.position
    }

    nonisolated static func isOffline(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                .internationalRoamingOff, .cannotFindHost, .cannotConnectToHost].contains(e.code)
    }

    /// A downloaded episode: the dub it was saved in plays from the file at
    /// once; the other dubs join the list when the site answers.
    private func playDownloaded(_ local: DownloadItem, episode ep: Episode, resume: Bool,
                                site: Task<Void, Never>?, token: UUID) async {
        trace("серия \(ep.number): скачана, играю с телефона")
        if let site { _ = await withTimeout(1, { await site.value }) }
        guard token == loadToken else { return }
        animeId = local.animeId ?? (anime.id > 0 ? anime.id : nil)
        translations = [local.translation]
        log("Серия \(ep.number) скачана (\(local.translation.team), \(local.quality)p), играю без сети")
        await play(local.translation, at: resumeSpot(ep, resume: resume))
        guard let r = try? await API.shared.episode(ep.id), token == loadToken else { return }
        var list = r.translations
        if !list.contains(where: { $0.id == local.translation.id }) { list.append(local.translation) }
        translations = TranslationPicker.sorted(list)
        if let same = translations.first(where: { $0.id == current?.id }) { current = same }
        if animeId == nil { animeId = r.animeId }
    }

    func goNext() async {
        if let next { await load(next, resume: true) }
    }

    func goPrevious() async {
        if let previous { await load(previous, resume: true) }
    }

    // MARK: Translations and quality

    func select(_ t: Translation) async {
        guard t != current else { return }
        Store.shared.setTeam(t, for: anime.slug)
        translations = TranslationPicker.sorted(translations)
        let position = currentTime
        await play(t, at: position > 5 ? position : nil)
    }

    func setQuality(_ q: Int) async {
        guard let t = current, q != quality else { return }
        UserDefaults.standard.set(q, forKey: Prefs.Key.quality)
        await play(t, at: currentTime, quality: q)
    }

    private func play(_ t: Translation, at position: Double?, quality wanted: Int? = nil,
                      tried: Set<Translation> = []) async {
        current = t
        skips = []
        setActiveSkip(nil)
        skipStatus = .none
        cues = []
        setSubtitle(nil)
        statusObservation = nil

        kodikQualities = []
        var kodikStream: (quality: Int, url: URL)?
        if t.isKodik, let src = t.src, let url = URL.lib(src) {
            let token = loadToken
            // Kodik's video files, played here like AnimeLib's; its web
            // player only when they can't be had.
            if !kodikWebOnly, let links = await KodikStream.shared.links(url), !links.isEmpty {
                guard token == loadToken, current == t else { return }
                let have = links.keys.sorted(by: >)
                let limit = Prefs.streamQuality
                let q = wanted.flatMap { w in have.first { $0 == w } }
                    ?? (limit == 0 ? have.first : (have.first { $0 <= limit } ?? have.last))!
                kodikQualities = have
                kodikStream = (q, links[q]!)
                log("Kodik: \(t.team) · \(t.typeLabel) · \(q)p в плеере приложения")
            }
        }
        if t.isKodik, kodikStream == nil, let src = t.src, let url = URL.lib(src) {
            player.pause()
            player.replaceCurrentItem(with: nil)
            quality = nil
            log("Kodik: \(t.team) · \(t.typeLabel) · веб-плеер Kodik")
            let token = loadToken
            mode = .loading
            if !(await Self.kodikPageWorks(url)) {
                guard token == loadToken, current == t else { return }
                log("Kodik не открыл \(t.team), беру другую озвучку")
                // Each translation is tried once, so two broken ones never take turns forever.
                let tried = tried.union([t])
                if let other = translations.first(where: { !tried.contains($0) && $0.isNative })
                    ?? translations.first(where: { !tried.contains($0) }) {
                    notice = "Kodik не открыл «\(t.team)», включил «\(other.team)»"
                    await play(other, at: position, tried: tried)
                } else {
                    mode = .message("Kodik не открыл эту серию. Попробуйте позже.")
                }
                return
            }
            guard token == loadToken, current == t else { return }
            kodikResume = position
            kodikPosition = position ?? 0
            mode = .kodik(url)
            if kodikLength > 0 {
                Store.shared.record(anime: anime, episode: episode, position: kodikPosition, duration: kodikLength,
                                    force: true, history: !isRewatch)
            }
            return
        }

        // A downloaded episode keeps the quality it was saved in.
        let saved = DownloadManager.shared.local(episode.id).flatMap { $0.translation.id == t.id ? $0 : nil }
        let q = kodikStream.map { Translation.Quality(href: $0.url.absoluteString, quality: $0.quality) }
            ?? wanted.flatMap { w in t.qualities.first { $0.quality == w } }
            ?? saved.flatMap { d in t.qualities.first { $0.quality == d.quality } }
            ?? t.pick(Prefs.streamQuality)
        guard let q else {
            mode = .message("У этого варианта нет видео.")
            return
        }
        quality = q.quality
        let token = loadToken
        if let kodikStream {
            offlineItem = nil
            candidates = [kodikStream.url]
        } else if let saved, saved.quality == q.quality, let file = DownloadManager.shared.fileURL(saved) {
            offlineItem = saved
            candidates = [file]
        } else if let cached = SmartCache.shared.file(episode: episode.id, translation: t.id, quality: q.quality) {
            // Downloaded ahead by «Умное воспроизведение»: from the phone,
            // the servers only as a fallback.
            offlineItem = nil
            SmartCache.shared.markPlayed(episode.id)
            log("Серия \(episode.number) уже на телефоне (умное воспроизведение), играю из кэша")
            candidates = [cached] + (await API.shared.videoURLs(t, q))
            guard token == loadToken, current == t else { return }
        } else {
            offlineItem = nil
            candidates = await VideoWarmup.shared.fastestFirst(await API.shared.videoURLs(t, q))
            guard token == loadToken, current == t else { return }
            log("Адрес видео готов через \(VideoWarmup.ms(since: openedAt)) мс")
        }
        var start = position
        if start == nil, let fresh = await Self.freshStart(anime: anime, episode: episode, translation: t, kodiks: kodikTranslations) {
            guard token == loadToken, current == t else { return }
            start = fresh.spot
            autoSkipped.formUnion(fresh.skipped)
            log("Опенинг в самом начале, начинаю сразу с \(Timecode.display(fresh.spot))")
        }
        candidateIndex = 0
        networkRetries = 0
        warmedSpots = []
        stallReopens = 0
        forceDirect = false
        networkFailed = false
        pendingSeek = start
        settledAt = nil
        mode = .native
        if autoplay { Task { await EpisodeThumbnails.shared.setPaused(true) } }
        if !t.isKodik { log("AnimeLib: \(t.team) · \(t.typeLabel) · \(q.quality)p") }
        startCandidate()
        if !t.subtitles.isEmpty { Task { await loadSubtitles(t) } }
        findSkips(t)
    }

    private func startCandidate() {
        guard candidateIndex < candidates.count else {
            // The connection dropped rather than the servers refusing: wait
            // for it and go round the servers again before giving up.
            if networkFailed, networkRetries < Self.networkRounds, !candidates.isEmpty {
                networkRetries += 1
                networkFailed = false
                let wait = Double(networkRetries) * 2
                log("Сеть пропала, пробую серверы снова через \(Int(wait)) с (\(networkRetries)/\(Self.networkRounds))")
                let token = loadToken
                Task { @MainActor [weak self] in
                    // Up to 20 s more while iOS sees no internet at all.
                    var waited = 0.0
                    repeat {
                        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                        waited += wait
                    } while !SiteSync.shared.online && waited < 20
                    guard let self, token == self.loadToken else { return }
                    self.candidateIndex = 0
                    self.startCandidate()
                }
                return
            }
            // If high quality failed on all servers, fall back once to a lighter quality.
            if let t = current, t.isNative, let curQ = quality,
               let lower = t.qualities.first(where: { $0.quality < curQ && $0.quality >= 480 }) {
                log("Не удалось открыть \(curQ)p, пробую \(lower.quality)p")
                quality = lower.quality
                let token = loadToken
                Task {
                    let urls = await VideoWarmup.shared.fastestFirst(await API.shared.videoURLs(t, lower))
                    guard token == self.loadToken, self.current == t else { return }
                    self.candidates = urls
                    self.candidateIndex = 0
                    self.startCandidate()
                }
                return
            }
            if let t = current, t.isKodik, !kodikWebOnly, SiteSync.shared.online {
                log("Видео Kodik не открылось в плеере приложения, включаю веб-плеер Kodik")
                kodikWebOnly = true
                let at = currentTime
                Task { await play(t, at: at > 5 ? at : nil) }
                return
            }
            Task { await EpisodeThumbnails.shared.setPaused(false) }
            mode = .message(SiteSync.shared.online
                ? "Не удалось загрузить видео. Можно выбрать другую озвучку или качество, подробности в Настройки → Логи."
                : "Нет интернета. Без сети открываются только скачанные серии.")
            return
        }
        let url = candidates[candidateIndex]
        log("Открываю видео \(url.isFileURL ? "с телефона" : "на " + (url.host ?? "?")) (\(candidateIndex + 1)/\(candidates.count))")
        trace("открываю видео на \(url.host ?? "?")")
        let item: AVPlayerItem
        var adopted = false
        let meta = streamMeta(url)
        if !url.isFileURL {
            log(meta != nil ? "Видео идёт через кэш: серия сохраняется на телефон" : "Видео напрямую с сервера (\(streamOffReason()))")
        }
        if !url.isFileURL, !player.isExternalPlaybackActive, !inPictureInPicture, meta == nil,
           let pre = VideoWarmup.shared.takePlayer(url), let ready = pre.player.currentItem {
            adopt(pre.player)
            item = ready
            adopted = true
            // Already at the spot it starts from: no seek needed.
            if let want = pendingSeek, let at = pre.start, abs(want - at) < 4 {
                pendingSeek = nil
            } else if pendingSeek == nil, pre.start != nil {
                pendingSeek = 0
            }
            log("Серия уже в буфере заранее: \(String(format: "%.1f", pre.buffered)) с видео")
        } else {
            // Through the cache, the episode is saved as it plays (an
            // asset opened ahead without it is left).
            let ready = url.isFileURL || meta != nil ? nil : VideoWarmup.shared.take(url)
            if ready != nil { log("Видео уже открыто заранее") }
            let asset: AVURLAsset
            if let ready {
                asset = ready
            } else if url.isFileURL {
                asset = AVURLAsset(url: url)
            } else if let meta {
                asset = StreamCache.asset(url, meta: meta, headers: VideoWarmup.headers)
            } else {
                asset = VideoWarmup.makeAsset(url)
            }
            item = AVPlayerItem(asset: asset)
        }
        candidateStarted = Date()
        // Ordinary stereo: no spatial audio and no head tracking.
        item.allowedAudioSpatializationFormats = []
        waitingFirstFrame = autoplay
        lastTickTime = -1
        // A short initial buffer for fast first frame; restored once running.
        item.preferredForwardBufferDuration = 4
        player.automaticallyWaitsToMinimizeStalling = false
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.statusChanged(item) }
        }
        if !adopted { player.replaceCurrentItem(with: item) }
        watchCandidate(item, index: candidateIndex)
        // Read ahead of time: its status won't change again, so it is
        // handled here.
        if item.status == .readyToPlay {
            Task { @MainActor [weak self] in self?.statusChanged(item) }
            return
        }
        // With a spot to continue from, playback starts only once the seek
        // is done, so it never runs from 0:00 first.
        if pendingSeek == nil, autoplay { player.play() }
    }

    static let networkRounds = 3

    /// AirPlay can't take a video that comes through the app: from then on
    /// this episode goes straight from the server.
    @ObservationIgnored private var forceDirect = false

    private func streamOffReason() -> String {
        if forceDirect { return "AirPlay" }
        if player.isExternalPlaybackActive { return "AirPlay" }
        if offlineItem != nil { return "скачана" }
        if current == nil || quality == nil { return "нет озвучки" }
        if current?.isKodik == true { return "Kodik" }
        return SmartCache.shared.whyNoStream
    }

    private func streamMeta(_ url: URL) -> StreamMeta? {
        guard !url.isFileURL, !forceDirect, !player.isExternalPlaybackActive, offlineItem == nil,
              let t = current, !t.isKodik, let q = quality, SmartCache.shared.streamAllowed else { return nil }
        return StreamMeta(episodeId: episode.id, translationId: t.id, quality: q, slug: anime.slug,
                          animeTitle: anime.title, episodeNumber: episode.number, team: t.team)
    }

    /// A lost or slow connection, as opposed to a server refusing the file.
    static func isNetwork(_ e: NSError) -> Bool {
        var err: NSError? = e
        while let cur = err {
            if cur.domain == NSURLErrorDomain {
                return [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet,
                        NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                        NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive,
                        NSURLErrorSecureConnectionFailed].contains(cur.code)
            }
            err = cur.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        // AVFoundation's own «can't reach the server» codes.
        return e.domain == AVFoundationErrorDomain && [-11800, -11819, -11863].contains(e.code)
    }

    /// A server that hasn't given the file's start in 5 seconds: the other
    /// servers are asked for the file's first bytes, and the episode moves
    /// to one that answers. When none has the file (a new episode is often
    /// on one server only), the slow one keeps loading: dropping it and
    /// coming back to it later started it all over again (12 s once).
    private func watchCandidate(_ item: AVPlayerItem, index: Int, waited: Double = 0) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, item === self.player.currentItem, item.status == .unknown,
                  self.candidateIndex == index else { return }
            let host = self.candidates[index].host ?? "?"
            let rest = Array(self.candidates[(index + 1)...])
            let token = self.loadToken
            let answered: [VideoWarmup.Probe]
            if rest.isEmpty {
                answered = []
            } else {
                let headers = VideoWarmup.headers
                answered = await withTimeout(2.5) { await VideoWarmup.probeAll(rest, headers: headers) } ?? []
            }
            guard token == self.loadToken, item === self.player.currentItem, item.status == .unknown,
                  self.candidateIndex == index else { return }
            let total = waited + 5
            if let best = answered.min(by: { $0.ms < $1.ms }) {
                log("Сервер \(host) не отдал видео за \(Int(total)) с, перехожу на \(best.url.host ?? "?") (ответил за \(best.ms) мс)")
                VideoWarmup.shared.forget(self.candidates[index].host)
                // Only the servers that have the file stay in line, the
                // fastest first, then the slow one as the last resort.
                let ok = answered.sorted { $0.ms < $1.ms }.map(\.url)
                self.candidates = Array(self.candidates[..<index]) + ok + [self.candidates[index]]
                self.candidateIndex = index
                self.startCandidate()
            } else if total < 25 {
                if waited == 0 {
                    log("Сервер \(host) долго отдаёт видео, а на других серверах этой серии нет — жду его")
                }
                self.watchCandidate(item, index: index, waited: total)
            } else {
                log("Сервер \(host) не отдал видео за \(Int(total)) с")
                self.networkFailed = true
                VideoWarmup.shared.forget(self.candidates[index].host)
                self.candidateIndex = self.candidates.count
                self.startCandidate()
            }
        }
    }

    /// What the player holds around where it stands, for the log.
    private func bufferState() -> String {
        guard let item = player.currentItem else { return "нет видео" }
        let now = item.currentTime().seconds
        let ranges = item.loadedTimeRanges.map(\.timeRangeValue)
            .map { "\(Int($0.start.seconds))–\(Int($0.end.seconds))" }.joined(separator: ", ")
        return "стоит на \(Int(now)), загружено \(ranges.isEmpty ? "ничего" : ranges)"
    }

    /// A stall that doesn't end: when nothing more arrives for 8 s, the
    /// connection is taken as dead and the video is opened again from the
    /// same spot (the second time on another server that has the file).
    /// Before, the player could wait forever on a dropped connection.
    private func watchStall() {
        stallWatch?.cancel()
        let item = player.currentItem
        let token = loadToken
        stallWatch = Task { @MainActor [weak self] in
            var lastEnd = -1.0
            var still = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled, token == self.loadToken,
                      let item, item === self.player.currentItem else { return }
                // Running again, or paused by hand: nothing to do.
                guard self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
                    if self.player.timeControlStatus == .playing { log("Видео снова идёт (\(self.bufferState()))") }
                    return
                }
                let end = item.loadedTimeRanges.map { $0.timeRangeValue.end.seconds }.max() ?? 0
                if end > lastEnd + 0.1 {
                    lastEnd = end
                    still = 0
                    continue
                }
                still += 2
                guard still >= 8 else { continue }
                self.reopenAfterStall()
                return
            }
        }
    }

    private func reopenAfterStall() {
        guard mode == .native, candidateIndex < candidates.count else { return }
        let at = currentTime
        stallReopens += 1
        let url = candidates[candidateIndex]
        let reason = player.reasonForWaitingToPlay?.rawValue ?? "?"
        log("Видео стоит 8 с, данные не идут (\(bufferState()), причина: \(reason)) — открываю заново с \(Timecode.display(at)) (\(stallReopens))")
        pendingSeek = at
        settledAt = nil
        openedAt = Date()
        if stallReopens >= 2, candidates.count > 1 {
            // Another server, only one that has the file.
            let rest = candidates.filter { $0 != url }
            let token = loadToken
            Task { @MainActor [weak self] in
                let headers = VideoWarmup.headers
                let ok = await withTimeout(3) { await VideoWarmup.probeAll(rest, headers: headers) } ?? []
                guard let self, token == self.loadToken else { return }
                if let best = ok.min(by: { $0.ms < $1.ms }) {
                    log("Перехожу на сервер \(best.url.host ?? "?") (ответил за \(best.ms) мс)")
                    VideoWarmup.shared.forget(url.host)
                    self.candidates = ok.sorted { $0.ms < $1.ms }.map(\.url) + [url]
                } else {
                    log("На других серверах этой серии нет, снова \(url.host ?? "?")")
                }
                self.candidateIndex = 0
                self.startCandidate()
            }
            return
        }
        startCandidate()
    }

    /// Once the video runs, buffering goes back to the careful defaults.
    private func afterStart(_ item: AVPlayerItem) {
        Task { await EpisodeThumbnails.shared.setPaused(false) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, item === self.player.currentItem else { return }
            item.preferredForwardBufferDuration = 30
            self.player.automaticallyWaitsToMinimizeStalling = true
            self.warmSkipTargets()
            if self.autoplay {
                SmartCache.shared.playerNeed = { [weak self] in
                    guard let self, self.mode == .native, let item = self.player.currentItem else { return (60, false) }
                    let ahead = VideoWarmup.buffered(item)
                    let left = self.duration > 0 ? self.duration - self.currentTime : 60
                    let waiting = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                    return (min(ahead + (left < 20 ? 20 : 0), 600), waiting || ahead < min(12, left - 1))
                }
                SmartCache.shared.plan(anime: self.anime, episodes: self.episodes, current: self.episode)
            }
            if self.autoplay, let nextEp = self.next {
                // The next episode's marks first: they say where it starts,
                // then its video is read up to that spot, paused.
                let nextAnime = self.anime
                let curTeam = self.current
                Task {
                    if let r = try? await API.shared.episode(nextEp.id) {
                        let kodiks = r.translations.filter(\.isKodik)
                        _ = await OpenSkips.shared.segments(anime: nextAnime, episode: nextEp, target: curTeam, kodikCandidates: kodiks)
                    }
                    guard item === self.player.currentItem else { return }
                    VideoWarmup.shared.warm(slug: nextAnime.slug, episode: nextEp, preroll: true, anime: nextAnime)
                }
            }
        }
    }

    /// A paused player reads nothing ahead by itself: the first seconds
    /// are read now, so a tap plays them at once.
    private func prerollPaused() {
        guard player.status == .readyToPlay, player.rate == 0 else { return }
        let item = player.currentItem
        player.preroll(atRate: 1) { [weak self] done in
            Task { @MainActor in
                guard let self, let item, item === self.player.currentItem else { return }
                let ranges = item.loadedTimeRanges.map { "\(Int($0.timeRangeValue.start.seconds))–\(Int($0.timeRangeValue.end.seconds))" }
                log("Заранее прочитано \(String(format: "%.1f", VideoWarmup.buffered(item))) с видео (\(done ? "готово" : "прервано"), загружено \(ranges.joined(separator: ", ")), стоит на \(Int(item.currentTime().seconds)))")
            }
        }
    }

    private func statusChanged(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            if autoplay { StreamCache.activate(item.asset) }
            log("Плеер прочитал файл через \(String(format: "%.1f", Date().timeIntervalSince(openedAt))) с")
            if candidateIndex < candidates.count, !candidates[candidateIndex].isFileURL {
                VideoWarmup.shared.noteStart(candidates[candidateIndex], seconds: Date().timeIntervalSince(candidateStarted))
            }
            if let seek = pendingSeek {
                pendingSeek = nil
                let d = item.duration.seconds
                // A spot past the end (another dub can be shorter) starts a bit before it.
                let target = d.isFinite && d > 0 ? min(seek, d - 3) : seek
                // A few seconds either way lets it jump to the nearest
                // keyframe, which is much faster than an exact frame.
                let tolerance = CMTime(seconds: 3, preferredTimescale: 600)
                seeking = true
                player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                            toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] done in
                    Task { @MainActor in
                        guard let self, item === self.player.currentItem else { return }
                        self.seeking = false
                        log("Перемотка на \(Timecode.display(target)): \(done ? "готово" : "прервана"), сейчас \(Timecode.display(self.currentTime)); видео через \(String(format: "%.1f", Date().timeIntervalSince(self.openedAt))) с")
                        self.settledAt = Date()
                        // Made ready ahead of time: it waits, paused, at the
                        // spot, with its first seconds read.
                        if self.autoplay { self.player.play() } else { self.prerollPaused() }
                        self.afterStart(item)
                    }
                }
            } else {
                settledAt = Date()
                log("Видео готово через \(String(format: "%.1f", Date().timeIntervalSince(openedAt))) с")
                if autoplay { player.play() } else { prerollPaused() }
                afterStart(item)
            }
        case .failed:
            let errDetail = (item.error as NSError?).map { "\($0.localizedDescription) [\($0.domain):\($0.code)]" } ?? "неизвестная ошибка"
            let eventDetail = item.errorLog()?.events.last?.errorComment.map { " (\($0))" } ?? ""
            log("Видео не открылось: \(errDetail)\(eventDetail)")
            if candidates[safe: candidateIndex]?.isFileURL == true, let t = current,
               let q = t.qualities.first(where: { $0.quality == quality }) {
                log("Скачанный файл не открылся, беру видео с сервера")
                offlineItem = nil
                let token = loadToken
                Task {
                    let urls = await VideoWarmup.shared.fastestFirst(await API.shared.videoURLs(t, q))
                    guard token == self.loadToken, self.current == t else { return }
                    self.candidates = urls
                    self.candidateIndex = 0
                    self.startCandidate()
                }
                return
            }
            if let e = item.error as NSError?, Self.isNetwork(e) { networkFailed = true }
            if candidateIndex < candidates.count { VideoWarmup.shared.forget(candidates[candidateIndex].host) }
            candidateIndex += 1
            startCandidate()
        default:
            break
        }
    }

    private func loadSubtitles(_ t: Translation) async {
        if let d = offlineItem, d.translation.id == t.id, let url = DownloadManager.shared.subtitleURL(d),
           let data = try? Data(contentsOf: url) {
            let parsed = SubtitleParser.parse(String(decoding: data, as: UTF8.self), format: d.subtitleFormat ?? "vtt")
            guard current == t else { return }
            cues = parsed
            log("Субтитры с телефона: \(parsed.count) строк")
            return
        }
        let sub = t.subtitles.first { $0.format == "vtt" } ?? t.subtitles.first { $0.format == "ass" } ?? t.subtitles.first
        guard let sub, let url = URL.lib(sub.src) else { return }
        var req = URLRequest(url: url)
        req.setValue(Prefs.site + "/", forHTTPHeaderField: "Referer")
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let text = String(decoding: data, as: UTF8.self)
            let parsed = SubtitleParser.parse(text, format: sub.format)
            guard current == t else { return }
            cues = parsed
            log("Субтитры (\(sub.format)): \(parsed.count) строк")
        } catch {
            log("Субтитры не загрузились: \(error.localizedDescription)")
        }
    }

    // MARK: Playback

    var currentTime: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? t : 0
    }

    var duration: Double {
        let d = player.currentItem?.duration.seconds ?? 0
        return d.isFinite ? d : 0
    }

    private func resetSeekState() {
        jumpTask?.cancel()
        jumpTask = nil
        seekBufferTask?.cancel()
        seekBufferTask = nil
        seekTarget = nil
        heldAim = nil
        seeking = false
        scrubbing = nil
        seekGeneration += 1
    }

    /// Lowers the target buffer during seeks so playback restarts as soon as a
    /// keyframe chunk arrives, then restores normal forward buffering.
    private func fastSeekBuffer() {
        seekBufferTask?.cancel()
        seekBufferTask = nil
        guard let item = player.currentItem else { return }
        item.preferredForwardBufferDuration = 4
        player.automaticallyWaitsToMinimizeStalling = false
    }

    private func restoreBufferLater(for item: AVPlayerItem?) {
        seekBufferTask?.cancel()
        guard let item else { return }
        let token = loadToken
        seekBufferTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled, self.loadToken == token,
                  item === self.player.currentItem else { return }
            item.preferredForwardBufferDuration = 30
            self.player.automaticallyWaitsToMinimizeStalling = true
        }
    }

    private func performSeek(
        to target: Double,
        toleranceBefore: Double,
        toleranceAfter: Double,
        onComplete: ((Bool) -> Void)? = nil
    ) {
        let d = duration
        let clamped = max(0, d > 0 ? min(d - 0.5, target) : target)
        position = clamped
        seeking = true
        seekGeneration += 1
        let gen = seekGeneration
        let token = loadToken
        let item = player.currentItem
        let shouldResume = player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate

        fastSeekBuffer()

        let t = CMTime(seconds: clamped, preferredTimescale: 600)
        let before = CMTime(seconds: toleranceBefore, preferredTimescale: 600)
        let after = CMTime(seconds: toleranceAfter, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: before, toleranceAfter: after) { [weak self] done in
            Task { @MainActor in
                guard let self, self.loadToken == token else { return }
                onComplete?(done)
                guard self.seekGeneration == gen else { return }
                self.seeking = false
                self.seekTarget = nil
                if done {
                    let actual = self.currentTime
                    if actual < clamped, clamped - actual < 3 {
                        self.heldAim = (clamped, Date())
                        self.position = clamped
                    } else if actual > 0 || clamped == 0 {
                        self.heldAim = nil
                        self.position = actual
                    }
                }
                if shouldResume, item === self.player.currentItem {
                    self.player.playImmediately(atRate: self.speed)
                }
                self.restoreBufferLater(for: item)
            }
        }
    }

    func seek(_ seconds: Double) {
        jumpTask?.cancel()
        jumpTask = nil
        seekTarget = nil
        performSeek(to: seconds, toleranceBefore: 2, toleranceAfter: 2)
    }

    /// Seeks from the line under the video: during dragging only updates the
    /// scrubber preview (zero lag); performs a fast keyframe seek when released.
    func scrub(to seconds: Double, final: Bool) {
        let clamped = max(0, length > 0 ? min(length - 0.5, seconds) : seconds)
        if final {
            jumpTask?.cancel()
            jumpTask = nil
            seekTarget = nil
            scrubbing = nil
            performSeek(to: clamped, toleranceBefore: 2, toleranceAfter: 2)
        } else {
            scrubbing = clamped
        }
    }

    /// Playing or about to: over AirPlay the rate can read 0 while the
    /// video plays on the other device, so the status counts too.
    var playsOrWaits: Bool {
        player.rate != 0 || player.timeControlStatus != .paused
    }

    func pause() {
        player.pause()
        // Some AirPlay receivers keep going after pause(); a zero rate stops them.
        if player.isExternalPlaybackActive, player.rate != 0 { player.rate = 0 }
    }

    func togglePlay() {
        if player.isExternalPlaybackActive {
            log("Пауза/пуск по AirPlay: rate \(player.rate), статус \(player.timeControlStatus.rawValue)")
        }
        if playsOrWaits {
            pause()
        } else {
            activateAudio()
            if duration > 0, currentTime >= duration - 0.5 { seek(0) }
            player.playImmediately(atRate: speed)
        }
    }

    /// Back or ahead by a few seconds. Accumulates rapid taps immediately on the
    /// UI and coalesces them into a single fast keyframe seek.
    func jump(_ by: Double) {
        let d = duration
        let base = seekTarget ?? (seeking ? position : currentTime)
        let to = max(0, d > 0 ? min(d - 0.5, base + by) : base + by)
        seekTarget = to
        position = to
        seeking = true
        jumpTask?.cancel()
        let token = loadToken
        jumpTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let self, !Task.isCancelled, self.loadToken == token else { return }
            self.jumpTask = nil
            self.performSeek(to: to, toleranceBefore: 1.5, toleranceAfter: 1.5)
        }
    }

    func setSpeed(_ s: Float) {
        speed = s
        player.defaultRate = s
        if player.rate > 0 { player.rate = s }
        log("Скорость: \(s)×")
    }

    private func setActiveSkip(_ s: SkipSegment?) {
        guard s != activeSkip else { return }
        activeSkip = s
    }

    func skip(_ s: SkipSegment, auto: Bool = false) {
        jumpTask?.cancel()
        jumpTask = nil
        seekTarget = nil
        let started = Date()
        let ahead = player.currentItem.map { VideoWarmup.bufferedAhead($0, at: s.to) } ?? false
        // Never jump backwards into the opening on a keyframe before s.to.
        performSeek(to: s.to, toleranceBefore: 0, toleranceAfter: 2) { [weak self] done in
            log("\(s.title) → \(Timecode.display(s.to)): \(done ? "готово" : "прервано") за \(String(format: "%.1f", Date().timeIntervalSince(started))) с\(ahead ? " (уже было в буфере)" : "")")
            guard !done, auto else { return }
            self?.autoSkipped.remove(s)
        }
    }

    /// The spot a skip jumps to is far ahead of what the player has read;
    /// the server is asked for that stretch of the file early, while the
    /// episode runs, so the jump doesn't wait for a cold server.
    private func warmSkipTargets() {
        guard mode == .native, let item = player.currentItem, item.status == .readyToPlay,
              candidateIndex < candidates.count else { return }
        let url = candidates[candidateIndex]
        let d = item.duration.seconds
        guard !url.isFileURL, d.isFinite, d > 60 else { return }
        let now = currentTime
        let headers = VideoWarmup.headers
        for s in skips where s.to > now + 30 && s.to < d - 5 && !warmedSpots.contains(Int(s.to)) {
            warmedSpots.insert(Int(s.to))
            let fraction = s.to / d
            let label = "\(s.title.lowercased()) (\(Timecode.display(s.to)))"
            Task.detached(priority: .utility) {
                await VideoWarmup.warmSpot(url, fraction: fraction, label: label, headers: headers)
            }
        }
    }

    /// Where an episode watched from the start begins: past the opening (and
    /// the dub's splash) at its very start when openings are skipped by
    /// themselves, so it never shows 0:00 and jumps a second later.
    static func freshStart(anime: Anime, episode: Episode, translation t: Translation,
                           kodiks: [Translation]) async -> (spot: Double, skipped: [SkipSegment])? {
        guard Prefs.skipOpening, t.isNative else { return nil }
        var marks = siteSkips(t).filter(\.atStart)
        if marks.isEmpty {
            // Usually known already (asked while the previous episode ran).
            let found = await withTimeout(0.4) {
                await OpenSkips.shared.segments(anime: anime, episode: episode, target: t, kodikCandidates: kodiks)
            }
            marks = (found ?? []).filter(\.atStart)
        }
        var spot = 0.0
        var used: [SkipSegment] = []
        for s in marks.sorted(by: { $0.from < $1.from }) where s.from <= spot + 2 && s.to > spot {
            spot = s.to
            used.append(s)
        }
        return spot > 5 ? (spot, used) : nil
    }

    /// Skipped without asking, by the settings.
    func skipsByItself(_ s: SkipSegment) -> Bool {
        s.atStart ? Prefs.skipOpening : Prefs.skipEnding
    }

    private static func siteSkips(_ t: Translation) -> [SkipSegment] {
        var out: [SkipSegment] = []
        if let op = t.opening, op.to > op.from { out.append(SkipSegment(kind: .opening, from: op.from, to: op.to)) }
        if let ed = t.ending, ed.to > ed.from { out.append(SkipSegment(kind: .ending, from: ed.from, to: ed.to)) }
        return out
    }

    /// What was found by sound, for the parts the site doesn't mark.
    /// Nil: the search couldn't run now (the reason comes with it).
    private func applySkips(_ found: [SkipSegment]?, problem: String?, site: [SkipSegment], token: UUID, translation t: Translation) {
        guard token == loadToken, current?.id == t.id else { return }
        guard let found else {
            skipStatus = .failed(problem ?? "звук не прочитался")
            return
        }
        let hasStart = site.contains { $0.atStart }
        let hasEnd = site.contains { !$0.atStart }
        let extra = found.filter { $0.atStart ? !hasStart : !hasEnd }
        if !extra.isEmpty {
            skips = (site + extra).sorted { $0.from < $1.from }
            if let at = settledAt, Date().timeIntervalSince(at) > 4 { warmSkipTargets() }
        }
        skipStatus = extra.isEmpty && site.isEmpty ? .nothing(problem ?? "общего звука с соседними сериями нет") : .found
    }

    private func otherSiteSkips(excluding currentId: Int) -> [SkipSegment] {
        // Prefer subtitles first (usually original Japanese timing), then other native dubs.
        let others = translations
            .filter { $0.id != currentId && (!$0.timecodes.isEmpty) }
            .sorted { ($0.isSubs ? 0 : 1, -$0.views) < ($1.isSubs ? 0 : 1, -$1.views) }
        var out: [SkipSegment] = []
        for tr in others {
            for s in Self.siteSkips(tr) where !out.contains(where: { $0.atStart == s.atStart }) {
                out.append(s)
            }
            if out.contains(where: { $0.atStart }) && out.contains(where: { !$0.atStart }) { break }
        }
        return out
    }

    /// Site's marks at once; missing OP/ED are fetched immediately from open APIs
    /// (AniSkip, AniLibria, Anime-Skip) and other translations' site marks.
    /// Audio comparison runs only if the user explicitly turns it on in Settings.
    private func findSkips(_ t: Translation) {
        let site = Self.siteSkips(t)
        skips = site
        let hasStart = site.contains { $0.atStart }
        let hasEnd = site.contains { !$0.atStart }
        guard t.isNative else { skipStatus = .none; return }
        if hasStart && hasEnd { skipStatus = .site; return }
        skipStatus = .searching
        let token = loadToken
        let ep = episode
        let titleAnime = anime
        let slug = anime.slug
        let list = episodes
        let nextEp = next
        let kodiks = kodikTranslations
        let otherMarks = otherSiteSkips(excluding: t.id)
        Task(priority: .userInitiated) { @MainActor in
            // Query Kodik & open APIs immediately alongside video loading (no artificial wait).
            var apiMarks = await OpenSkips.shared.segments(
                anime: titleAnime, episode: ep, target: t, kodikCandidates: kodiks, duration: self.duration
            )
            guard token == self.loadToken, self.current?.id == t.id else { return }

            // Fill any still-missing parts from other translations' site timecodes (subs first).
            for s in otherMarks {
                let hasKind = apiMarks.contains { $0.atStart == s.atStart }
                if !hasKind { apiMarks.append(s) }
            }
            if !apiMarks.isEmpty {
                self.applySkips(apiMarks, problem: nil, site: site, token: token, translation: t)
            }

            let curHasStart = self.skips.contains { $0.atStart }
            let curHasEnd = self.skips.contains { !$0.atStart }
            if curHasStart && curHasEnd { return }

            guard Prefs.detectSkips else {
                if self.skips.isEmpty {
                    self.skipStatus = .nothing("меток в базах нет")
                }
                return
            }

            if let known = await SkipDetector.shared.cached(episode: ep.id, translation: t) {
                let why = await SkipDetector.shared.problem(episode: ep.id, translation: t)
                self.applySkips(known + apiMarks, problem: why, site: site, token: token, translation: t)
            } else {
                var waited = 0
                while token == self.loadToken, !(self.autoplay && !self.waitingFirstFrame && self.isPlaying && !self.isWaiting) {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    waited += 1
                    if waited > 3600 { return }
                }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard token == self.loadToken, self.current?.id == t.id else { return }
                let found = await SkipDetector.shared.segments(
                    slug: slug, anime: titleAnime, episodes: list, episode: ep, translation: t, durationHint: self.duration
                ) { partial in
                    Task { @MainActor in
                        self.applySkips(partial + apiMarks, problem: nil, site: site, token: token, translation: t)
                    }
                }
                let why = await SkipDetector.shared.problem(episode: ep.id, translation: t)
                let combined = (found ?? []) + apiMarks
                self.applySkips(combined.isEmpty ? found : combined, problem: why, site: site, token: token, translation: t)
            }
            guard token == self.loadToken, let nextEp,
                  let r = try? await API.shared.episode(nextEp.id),
                  let same = r.translations.first(where: { $0.isNative && $0.teamId == t.teamId && $0.typeId == t.typeId })
            else { return }
            _ = await SkipDetector.shared.segments(slug: slug, anime: titleAnime, episodes: list, episode: nextEp, translation: same)
        }
    }

    private func tick(_ t: Double) {
        guard t.isFinite, mode == .native else { return }
        // The first moment the picture really moves (the player can say it
        // plays before the file is even read).
        if waitingFirstFrame, autoplay, settledAt != nil, player.rate > 0 {
            if lastTickTime >= 0, t > lastTickTime + 0.05 {
                waitingFirstFrame = false
                log("Видео пошло через \(String(format: "%.1f", Date().timeIntervalSince(openedAt))) с после нажатия")
            }
            lastTickTime = t
        }
        if !seeking {
            if let aim = heldAim, t < aim.at, aim.at - t < 3, Date().timeIntervalSince(aim.since) < 5 {
                position = aim.at
            } else {
                heldAim = nil
                position = t
            }
        }
        let d = duration
        if d != length { length = d }
        let text = subtitlesOn && !cues.isEmpty ? SubtitleParser.text(at: t, in: cues) : nil
        if text != subtitleText { setSubtitle(text) }

        let inside = skips.first { t >= $0.from && t < $0.to - 1 }
        setActiveSkip(inside)
        if let s = inside, skipsByItself(s), !autoSkipped.contains(s) {
            autoSkipped.insert(s)
            log("Пропускаю \(s.kind.rawValue): \(Timecode.display(s.from))–\(Timecode.display(s.to))")
            skip(s, auto: true)
        }

        record(force: false)

        // Only after a few seconds of real playback at the new spot, so a
        // resume or a seek doesn't count as watching.
        let settled = settledAt.map { Date().timeIntervalSince($0) > 8 } ?? false
        if settled, WatchRule.isFinished(position: t, duration: d, endingStart: endingStart),
           !markedViewed.contains(episode.id) {
            markedViewed.insert(episode.id)
            if manualWatched == false { manualWatched = nil }
            if Prefs.markViewed, Auth.shared.isLoggedIn, let animeId, let cur = current {
                log("Отмечаю серию \(episode.number) просмотренной на сайте: \(Timecode.display(t)) из \(Timecode.display(d))")
                SiteSync.shared.markViewed(animeId: animeId, translationId: cur.id, slug: anime.slug)
            }
        }
    }

    private func record(force: Bool) {
        // Made ready ahead of time or kept after closing: nothing was watched.
        // Marked watched by hand: the spot no longer moves the record back.
        guard autoplay, manualWatched != true else { return }
        let pos: Double
        let dur: Double
        switch mode {
        case .native:
            pos = currentTime
            dur = duration
        case .kodik:
            pos = kodikPosition
            dur = kodikLength
        default:
            return
        }
        guard dur > 0, pos > 0 else { return }
        if let from = notBegunAt {
            guard abs(pos - from) >= 30 else { return }
            notBegunAt = nil
            log("Серия \(episode.number): смотрят дальше — тайтл снова начат")
        }
        guard force || Date().timeIntervalSince(lastRecord) > 5 else { return }
        let save = force || Date().timeIntervalSince(lastSave) > 20
        lastRecord = Date()
        if save { lastSave = Date() }
        let ending = mode == .native ? endingStart : nil
        saveSpot(pos, dur, force: force, save: save, ending: ending)
    }

    private var isRewatch: Bool {
        if let rewatching { return rewatching }
        // Behind the title's spot, or watched already (the last one out,
        // opened again): the site keeps it as seen to the end.
        let again = SiteSync.shared.isBehind(episode, slug: anime.slug, episodes: episodes)
            || SiteSync.shared.isWatched(episode, slug: anime.slug, episodes: episodes)
        rewatching = again
        if again { log("Серия \(episode.number) уже просмотрена или позади: сайт и «Продолжить» остаются на месте") }
        return again
    }

    /// The spot here and on the site; an episode watched again keeps only its own.
    private func saveSpot(_ pos: Double, _ dur: Double, force: Bool, save: Bool, ending: Double?) {
        let again = isRewatch
        Store.shared.record(anime: anime, episode: episode, position: pos, duration: dur, force: save,
                            endingStart: ending, history: !again)
        guard !again else { return }
        SiteSync.shared.push(anime: anime, episode: episode, next: next, position: pos, duration: dur,
                             translation: current, force: force, endingStart: ending)
    }

    /// Where this episode's ending starts, from any source the player has.
    private var endingStart: Double? {
        skips.first(where: { $0.kind == .ending })?.from ?? current?.ending?.from
    }

    // MARK: Watched

    var isWatched: Bool {
        manualWatched ?? SiteSync.shared.isWatched(episode, slug: anime.slug, episodes: episodes)
    }

    /// The «Просмотрено» button, here and on the site.
    func toggleWatched() {
        let watched = !isWatched
        let pos: Double
        let dur: Double
        switch mode {
        case .kodik:
            pos = kodikPosition
            dur = kodikLength
        default:
            pos = currentTime
            dur = duration
        }
        let length = dur > 0 ? dur : (Store.shared.progress[episode.id]?.duration ?? 0)
        // The site keeps one spot per title: an episode well behind it is
        // marked in the app only. Taking the mark off the last one watched
        // still puts the site back on it.
        let point = SiteSync.shared.resumePoint(slug: anime.slug, episodes: episodes)?.episode
        let at = index ?? 0
        let pointAt = point.flatMap { p in episodes.firstIndex { $0.id == p.id } }
        // Taking the mark off takes it off every episode after this one too:
        // the site goes back to this one.
        let moveSite: Bool = {
            guard let pointAt else { return true }
            return watched ? at >= pointAt : true
        }()
        _ = pointAt
        let history = moveSite
        manualWatched = watched
        rewatching = nil
        log("Серия \(episode.number): \(watched ? "отмечена просмотренной" : "отметка снята") вручную")
        if watched {
            markedViewed.insert(episode.id)
            if length > 0 {
                Store.shared.record(anime: anime, episode: episode, position: length, duration: length, force: true,
                                    history: history, seen: true)
            }
            if Prefs.markViewed, Auth.shared.isLoggedIn, let animeId, let cur = current {
                SiteSync.shared.markViewed(animeId: animeId, translationId: cur.id, slug: anime.slug)
            }
        } else {
            markedViewed.remove(episode.id)
            let later = Array(episodes.dropFirst(at + 1))
            for e in later { markedViewed.remove(e.id) }
            let n = Store.shared.unmark(later.map(\.id))
            if !later.isEmpty { log("Отметка снята и с \(later.count) следующих серий (\(n) были отмечены в приложении)") }
            if at == 0 {
                // The first one unmarked: the title isn't begun any more.
                if length > 0 {
                    Store.shared.record(anime: anime, episode: episode, position: 0, duration: length,
                                        force: true, history: false, seen: false)
                }
                Store.shared.removeHistory(anime.slug)
                notBegunAt = pos
                log("Тайтл снова не начат: убран из «Продолжить просмотр»")
            } else if length > 0 {
                let finished = WatchRule.isFinished(position: pos, duration: length, endingStart: endingStart)
                Store.shared.record(anime: anime, episode: episode, position: finished ? 0 : pos,
                                    duration: length, force: true, history: history, seen: false)
            }
        }
        let finishedNow: Bool = WatchRule.isFinished(position: pos, duration: length, endingStart: endingStart)
        let sitePosition: Double = watched ? length : (at == 0 || finishedNow ? 0 : pos)
        SiteSync.shared.setWatched(watched, anime: anime, episode: episode, next: next,
                                   position: sitePosition, duration: length, translation: current,
                                   moveSite: moveSite)
    }

    private func setSubtitle(_ text: String?) {
        subtitleText = text
    }

    // MARK: Kodik

    /// Kodik answers some links with "страницы не существует"; check before showing it.
    nonisolated static func kodikPageWorks(_ url: URL) async -> Bool {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue(Prefs.site + "/", forHTTPHeaderField: "Referer")
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: req) else { return true }
        let (data, response) = result
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        let text = String(decoding: data.prefix(200_000), as: UTF8.self)
        // Working pages carry the phrase too, in a script shown only outside a frame;
        // a missing page has an error status and no player data (vInfo.hash).
        if status >= 400 || (text.contains("страницы не существует") && !text.contains("vInfo.hash")) {
            log("Kodik ответил: страница не найдена (HTTP \(status))")
            return false
        }
        return true
    }

    func kodikTime(_ t: Double) {
        guard case .kodik = mode, t.isFinite, t >= 0 else { return }
        kodikPosition = t
        record(force: false)
        if WatchRule.isFinished(position: t, duration: kodikLength), !markedViewed.contains(episode.id) {
            markedViewed.insert(episode.id)
            if Prefs.markViewed, Auth.shared.isLoggedIn, let animeId, let cur = current {
                SiteSync.shared.markViewed(animeId: animeId, translationId: cur.id, slug: anime.slug)
            }
        }
    }

    func kodikDuration(_ d: Double) {
        guard d.isFinite, d > 0 else { return }
        kodikLength = d
    }

    func kodikEnded() {
        guard case .kodik = mode else { return }
        if kodikLength > 0 {
            saveSpot(kodikLength, kodikLength, force: true, save: true, ending: nil)
        }
        if Prefs.autoNext, let next { Task { await load(next, resume: false) } }
    }

    // MARK: Notices

    func clearNotice() { notice = nil }

    private func didEnd(_ item: AVPlayerItem?) {
        guard let item, item === player.currentItem else { return }
        saveSpot(duration, duration, force: true, save: true, ending: nil)
        if Prefs.autoNext, let next {
            Task { await load(next, resume: false) }
        }
    }
}

extension String {
    /// «опенинг 1:02–2:32» → «Опенинг 1:02–2:32».
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
