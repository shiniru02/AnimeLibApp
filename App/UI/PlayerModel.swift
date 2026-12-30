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
        case message(String)
    }

    let anime: Anime
    private(set) var episodes: [Episode]
    var episode: Episode
    var translations: [Translation] = []
    var current: Translation?
    var quality: Int?
    /// The qualities Kodik gave for the episode playing from it.
    var kodikQualities: [Int] = []
    /// What the quality button offers for the current dub.
    var qualityChoices: [Int] {
        guard let t = current else { return [] }
        return t.isKodik ? kodikQualities : t.qualities.map(\.quality)
    }
    var mode: Mode = .loading
    var subtitleText: String?
    /// Parts to skip as found: the site's marks, else what was found by sound.
    var foundSkips: [SkipSegment] = []
    /// What is shown and skipped: the found parts, the user's own fixes over them.
    var skips: [SkipSegment] {
        get {
            guard let t = current else { return foundSkips }
            return SkipFixes.shared.applied(foundSkips, episode: episode.id, team: SkipDetector.teamKey(t))
        }
        set { foundSkips = newValue }
    }
    /// The parts as they play and are drawn on the line: with «Эндинг до
    /// конца серии» the ending runs to the end of the video.
    var playSkips: [SkipSegment] { Self.toTheEnd(skips, length: length, on: Prefs.endingToEnd) }

    /// The last ending takes all that comes after it, to the end of the
    /// video: what was after it (the dub's splash) goes into it.
    nonisolated static func toTheEnd(_ list: [SkipSegment], length: Double, on: Bool) -> [SkipSegment] {
        guard on, length > 0, let e = list.filter({ $0.kind == .ending && $0.from < length }).max(by: { $0.from < $1.from }),
              e.to < length else { return list }
        let whole = SkipSegment(kind: e.kind, from: e.from, to: length, hint: e.hint, source: e.source)
        return list.filter { $0 != e && $0.from < e.from } + [whole]
    }
    /// A mark being set by hand («Исправить»): its panel is open while not nil.
    var fixDraft: SkipFixDraft?
    /// The part being played now, for the skip button.
    var activeSkip: SkipSegment?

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
    var skipStatus: SkipStatus = .none

    /// Subtitles show by themselves when the picked version has them (Settings can turn them off).
    var subtitlesOn = Prefs.subtitles

    private(set) var player = AVPlayer.playsOn()

    /// Picture in picture is running; it may outlive this screen.
    var inPictureInPicture = false
    private var screenClosed = false

    // Playback state, for the episode row.
    var position: Double = 0
    var length: Double = 0
    /// Finger position on the scrubber while seeking; isolated here so scrubbing doesn't re-render the whole screen.
    var scrubbing: Double?
    var isScrubbing: Bool { scrubbing != nil }
    private(set) var isPlaying = false
    /// Playing, but waiting for the video to load (the spinner on the video).
    private(set) var isWaiting = false
    /// Speed from the «⋯» menu; kept for the next episodes of this launch.
    var speed: Float = 1
    /// A short note shown over the player, e.g. when Kodik failed and another dub was picked.
    var notice: String?

    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var externalObservation: NSKeyValueObservation?
    #if DEBUG
    /// Tests: where the video is and how long, without a video.
    @ObservationIgnored var spotForTests: (at: Double, length: Double)?
    #endif
    /// Kodik's file didn't open in the player: its links are asked anew, once.
    @ObservationIgnored var kodikReopened = false
    /// Pauses before asking Kodik again for a video it didn't give.
    @ObservationIgnored static var kodikRetryPauses: [Double] = [2, 5]
    /// Kodik gave no video: «Повторить» under the message, from this spot.
    var kodikRetrySpot: Double??
    /// Asks Kodik for the video's links (true: new ones, not the kept ones).
    @ObservationIgnored static var kodikLinks: (URL, Bool) async -> [Int: URL]? = {
        #if DEBUG
        // Checks the screen for a Kodik video that never comes.
        if UserDefaults.standard.bool(forKey: "debugKodikNoVideo") { return nil }
        #endif
        return await KodikStream.shared.links($0, fresh: $1)
    }
    @ObservationIgnored var refreshingLink = false
    @ObservationIgnored var linkRenewals: [Date] = []
    /// Kodik's file wouldn't come through the cache: its stream plays the
    /// plain way for this episode.
    @ObservationIgnored var kodikDirect = false
    /// How far the video is loaded, and since when it hasn't grown.
    @ObservationIgnored var loadedEnd = -1.0
    @ObservationIgnored var grewAt = Date()
    /// Kodik's new links, asked for while the video still runs on what it has.
    @ObservationIgnored var spareLinks: (episode: Int, translation: Translation, links: [Int: URL], at: Date)?
    @ObservationIgnored var spareAskedAt = Date.distantPast
    /// Opening was cut off while the app was away: taken up again on return.
    @ObservationIgnored var cutOff = false
    @ObservationIgnored var cutOffSpot: Double?
    /// Paused by the user, as opposed to a video that broke off.
    @ObservationIgnored var pausedByHand = false
    /// The video being opened stays paused at its spot.
    @ObservationIgnored var openPaused = false

    var cues: [SubtitleCue] = []
    private var timeObserver: Any?
    var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var brokeObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    @ObservationIgnored var stallWatch: Task<Void, Never>?
    /// Reopenings after a stall in this episode; the second one tries another server.
    @ObservationIgnored var stallReopens = 0
    var candidates: [URL] = []
    var candidateIndex = 0
    /// What the servers of this episode answered as it opened.
    @ObservationIgnored var race: ServerRace?
    /// Servers left for being slow in this episode: not gone back to while
    /// another one still loads, or two slow ones would take turns forever.
    @ObservationIgnored var leftSlow: Set<URL> = []
    /// Closed for good: nothing waits for this player any more.
    @ObservationIgnored var stopped = false
    /// Rounds over all servers again after the network dropped (walking,
    /// a change of cell); reset as each video opens.
    var networkRetries = 0
    /// Skip targets whose stretch of the file was already asked for.
    @ObservationIgnored var warmedSpots: Set<Int> = []
    /// The last server failure was the connection, not the file.
    var networkFailed = false
    @ObservationIgnored var candidateStarted = Date()
    /// The download being played, when the episode is on the phone.
    var offlineItem: DownloadItem?
    var pendingSeek: Double?
    @ObservationIgnored var settledAt: Date?
    @ObservationIgnored var openedAt = Date()
    /// Set until the picture first moves, for the timing line in the log.
    @ObservationIgnored var waitingFirstFrame = false
    var animeId: Int?
    var markedViewed: Set<Int> = []
    /// Skipped by itself once per episode; seeking back in plays it.
    var autoSkipped: Set<SkipSegment> = []
    /// Where the ending starts in the Kodik dub that plays (its marks are on
    /// its page, not in the site's answer).
    @ObservationIgnored var kodikEnding: Double?
    var loadToken = UUID()
    /// The last dub or quality asked for: an answer about an earlier one is late.
    @ObservationIgnored var playRequest = UUID()
    /// Pause was pressed: the end of a seek, late data or a link asked for
    /// again must not start the video by themselves. Any play lifts it.
    @ObservationIgnored var held = false
    var lastRecord = Date.distantPast
    var lastSave = Date.distantPast
    /// Jumped to another place: the site hears of it once it plays there.
    var savesAfterJump = false
    private var started = false
    var isStarted: Bool { started }
    /// The first episode was unmarked by hand at this spot: the title stays
    /// not begun until it is watched on for a while (30 s), so the player
    /// left open or closed right away doesn't put it back in «Продолжить».
    @ObservationIgnored var notBegunAt: Double?
    /// Unmarked by hand while standing in the ending: until the spot is back
    /// before it nothing is recorded, or the same second would mark the
    /// episode again, here and on the site.
    @ObservationIgnored var unmarkedAtEnd = false
    /// Off while the player is only made ready ahead of time (or kept after
    /// closing): it then loads and seeks but stays paused and records nothing.
    @ObservationIgnored var autoplay = true
    /// Standing, paused, at a spot another device left: not this device's
    /// watching, so it isn't recorded until it plays.
    @ObservationIgnored var followed = false
    /// Started from the phone before the site said where the title stands:
    /// nothing is saved until it does, or its newer spot would be lost.
    @ObservationIgnored var waitsForSpot = false
    /// «Продолжить» opened it: the title's spot may turn out to be in
    /// another episode, watched on another device.
    @ObservationIgnored var continuesTitle = false
    /// The episode list came from the phone; the site's is still to come.
    @ObservationIgnored var listFromPhone = false
    /// The episode's other dubs, on their way.
    @ObservationIgnored var dubsComing: Task<Void, Never>?
    /// Made ready ahead of time and not shown yet.
    @ObservationIgnored private(set) var isPrepared = false
    @ObservationIgnored private var audioActive = false
    @ObservationIgnored var seeking = false
    @ObservationIgnored var seekTarget: Double?
    /// Where a jump or seek was aimed. The player lands on the keyframe
    /// before it (up to a second or two early); the line stays at the aim
    /// until the video catches up, so it never springs back.
    @ObservationIgnored var heldAim: (at: Double, since: Date)?
    @ObservationIgnored var seekGeneration = 0
    @ObservationIgnored var jumpTask: Task<Void, Never>?
    @ObservationIgnored var seekBufferTask: Task<Void, Never>?
    @ObservationIgnored var lastTickTime: Double = -1
    /// Where the player stands and what it has loaded, as it last reported:
    /// a tap reads these instead of waiting for the player.
    @ObservationIgnored var playerTime: Double = 0
    @ObservationIgnored var buffer: BufferWatch?
    /// Set by the «Просмотрено» button for this episode; nil goes by the record.
    var manualWatched: Bool?
    /// An episode behind the one the title is up to (watched again, or
    /// skipped then): its
    /// spot is kept for it, but the site, the title's «Продолжить» and Kiku
    /// stay where they are. Worked out at the first save of the episode.
    @ObservationIgnored var rewatching: Bool?
    /// AirPlay can't take a video that comes through the app: from then on
    /// this episode goes straight from the server.
    @ObservationIgnored var forceDirect = false

    init(anime: Anime, episodes: [Episode], episode: Episode) {
        self.anime = anime
        self.episodes = episodes
        self.episode = episode
    }

    /// The site's list in place of the one kept on the phone.
    func take(_ list: [Episode]) {
        guard list != episodes, let same = list.first(where: { $0.id == episode.id }) else { return }
        episodes = list
        if same != episode { episode = same }
        guard autoplay else { return }
        Task {
            await SmartCache.shared.playerFirst()
            guard autoplay, !stopped, settledAt != nil else { return }
            SmartCache.shared.plan(anime: anime, animeId: animeId, episodes: episodes, current: episode)
        }
    }

    /// The title page was opened on last time's list, and the site's has come.
    func takeList(_ list: [Episode], of slug: String) {
        guard listFromPhone, slug == anime.slug, !list.isEmpty else { return }
        listFromPhone = false
        take(list)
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
            MainActor.assumeIsolated { self?.stalled(item) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.didEnd(item) }
        }
        brokeObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            MainActor.assumeIsolated {
                guard let self, let item, item === self.player.currentItem, self.mayRenewLink else { return }
                log("Видео Kodik оборвалось: \(error?.localizedDescription ?? "?") [\(error?.domain ?? "?"):\(error?.code ?? 0)]")
                self.renewKodikLink("видео оборвалось", paused: false)
            }
        }
        // The site's spot and the episode's videos are fetched side by side.
        let slug = anime.slug
        let site = Task {
            async let shared: Void = ProgressSync.shared.pull(maxAge: 10)
            await SiteSync.shared.refreshIfStale(slug)
            await shared
        }
        await load(episode, resume: true, waitFor: site)
    }

    /// The data ran out: the player waits for more and goes on by itself,
    /// unless pause was pressed meanwhile.
    func stalled(_ item: AVPlayerItem?) {
        guard autoplay, !held, item === player.currentItem else { return }
        log("Видео остановилось, ждёт данных: продолжаю, как только догрузится (\(bufferState()))")
        player.automaticallyWaitsToMinimizeStalling = true
        player.play()
        watchStall()
        SmartCache.shared.yieldToPlayer()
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
                // Moved to another device's spot while paused, now played
                // from the lock screen: it is watched again.
                if playing, !self.autoplay, NowPlaying.shared.model === self { self.autoplay = true }
                // A jump, or data that ran out, stops it for a moment by
                // itself: that is no pause to save at once.
                if self.isPlaying && !playing {
                    self.record(force: self.held || !(self.seeking || p.currentItem?.isPlaybackBufferEmpty == true))
                }
                self.isPlaying = playing
                if playing {
                    // Started from outside too (picture in picture); a late
                    // report of what was before the pause doesn't count.
                    if p.timeControlStatus != .paused { self.held = false }
                    self.openPaused = false
                    self.pausedByHand = false
                } else if let item = p.currentItem {
                    self.pausedByHand = item.status == .readyToPlay && item.error == nil && !item.isPlaybackBufferEmpty
                }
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
    func adopt(_ p: AVPlayer) {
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

    func activateAudio() {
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
        held = false
        isPrepared = false
        SmartCache.shared.markPlayed(episode.id)
        StreamCache.opened(player.currentItem?.asset)
        comesFirst()
        activateAudio()
        openedAt = Date()
        trace("готовый плеер: запуск (\(wasReady ? "готов" : "ещё грузится"))")
        // Something went wrong while it waited: a plain load, as for a new player.
        let failed = player.currentItem?.status == .failed
        if case .message = mode { return reloadFresh("заранее не получилось") }
        if mode == .native, player.currentItem == nil || failed { return reloadFresh("видео не открылось") }
        let ahead = buffer?.buffered(from: playerTime) ?? 0
        if wasReady { StreamCache.activate(player.currentItem?.asset) }
        log(wasReady ? "Серия была готова заранее (в буфере \(String(format: "%.1f", ahead)) с), запускаю" : "Серия готовилась заранее, догружаю")
        guard mode == .native, player.currentItem != nil else { return }
        waitingFirstFrame = true
        lastTickTime = playerTime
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
        stopped = true
        if autoplay {
            StreamCache.activate(nil)
            SmartCache.shared.playerClosed()
        }
        resetSeekState()
        Task { await EpisodeThumbnails.shared.setPaused(false) }
        record(force: true)
        Store.shared.persist()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let brokeObserver { NotificationCenter.default.removeObserver(brokeObserver) }
        brokeObserver = nil
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        stallObserver = nil
        statusObservation = nil
        rateObservation = nil
        externalObservation = nil
        player.replaceCurrentItem(with: nil)
        buffer = nil
        subtitleText = nil
    }
}

extension String {
    /// «опенинг 1:02–2:32» → «Опенинг 1:02–2:32».
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
