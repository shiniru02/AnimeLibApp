import AVFoundation
import AVKit
import Foundation

/// Seeking, speed, skips and saving the spot.
extension PlayerModel {
    // MARK: Playback

    var currentTime: Double {
        #if DEBUG
        if let spotForTests { return spotForTests.at }
        #endif
        let t = player.currentTime().seconds
        return t.isFinite ? t : 0
    }

    var duration: Double {
        #if DEBUG
        if let spotForTests { return spotForTests.length }
        #endif
        let d = player.currentItem?.duration.seconds ?? 0
        return d.isFinite ? d : 0
    }

    func resetSeekState() {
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
            item.preferredForwardBufferDuration = self.bufferAhead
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
        followed = false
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
                    self.savesAfterJump = true
                    let actual = self.currentTime
                    if actual < clamped, clamped - actual < 3 {
                        self.heldAim = (clamped, Date())
                        self.position = clamped
                    } else if actual > 0 || clamped == 0 {
                        self.heldAim = nil
                        self.position = actual
                    }
                }
                if shouldResume, !self.held, item === self.player.currentItem {
                    self.player.playImmediately(atRate: self.speed)
                }
                self.restoreBufferLater(for: item)
            }
        }
    }

    /// Another device went further while this player stood paused: it moves
    /// to that spot, still paused. `was`: the episode the title stood on here.
    func followOtherDevice(from was: Int?) async {
        guard !playsOrWaits, !inPictureInPicture, was == episode.id, manualWatched == nil, rewatching != true,
              mode != .loading, let point = SiteSync.shared.resumePoint(slug: anime.slug, episodes: episodes) else { return }
        log("Плеер на паузе: перехожу на \(point.episode.label), \(Timecode.display(point.position)) — досмотрено на другом устройстве")
        if point.episode.id == episode.id, mode == .native, settledAt != nil {
            performSeek(to: point.position, toleranceBefore: 2, toleranceAfter: 2)
            followed = true
            return
        }
        // Nothing of the old spot is saved on the way out.
        autoplay = false
        await load(point.episode, resume: true)
    }

    /// To a spot that came from another device, at any moment of the start.
    func moveTo(_ spot: Double) {
        if settledAt == nil, player.currentItem?.status != .readyToPlay {
            pendingSeek = spot
        } else {
            performSeek(to: spot, toleranceBefore: 2, toleranceAfter: 2)
        }
    }

    func seek(_ seconds: Double) {
        waitsForSpot = false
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
            waitsForSpot = false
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
        held = true
        player.pause()
        // Some AirPlay receivers keep going after pause(); a zero rate stops them.
        if player.isExternalPlaybackActive, player.rate != 0 { player.rate = 0 }
    }

    func togglePlay() {
        // Written down with the time it took: a press that does nothing, or
        // a video player that answers late, shows in the log.
        let pressed = Date()
        let was = "rate \(player.rate), статус \(player.timeControlStatus.rawValue)\(seeking ? ", идёт перемотка" : "")\(player.isExternalPlaybackActive ? ", AirPlay" : "")"
        trace("нажата пауза/пуск")
        defer {
            let took = Int(Date().timeIntervalSince(pressed) * 1000)
            log("\(held ? "Пауза" : "Пуск") на \(Timecode.display(position)) (было: \(was); \(took) мс)")
            trace("пауза/пуск: готово за \(took) мс")
        }
        if !autoplay {
            // Loaded paused at another device's spot.
            activate()
        } else if playsOrWaits {
            pause()
        } else {
            held = false
            activateAudio()
            if duration > 0, currentTime >= duration - 0.5 { seek(0) }
            player.playImmediately(atRate: speed)
        }
    }

    /// Back or ahead by a few seconds. Accumulates rapid taps immediately on the
    /// UI and coalesces them into a single fast keyframe seek.
    func jump(_ by: Double) {
        waitsForSpot = false
        let d = duration
        // From the time shown: the picture may stand a little before it.
        let base = seekTarget ?? (seeking || heldAim != nil ? position : currentTime)
        let to = max(0, d > 0 ? min(d - 0.5, base + by) : base + by)
        seekTarget = to
        position = to
        seeking = true
        // A seek still on its way is an old one now: its end must not bring
        // the time back, nor make the next press count from there.
        seekGeneration += 1
        jumpTask?.cancel()
        let token = loadToken
        jumpTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let self, !Task.isCancelled, self.loadToken == token else { return }
            self.jumpTask = nil
            // Never past the time shown, or it would leap on once there.
            self.performSeek(to: to, toleranceBefore: 1.5, toleranceAfter: 0)
        }
    }

    func setSpeed(_ s: Float) {
        speed = s
        player.defaultRate = s
        if player.rate > 0 { player.rate = s }
        log("Скорость: \(s)×")
    }

    func setActiveSkip(_ s: SkipSegment?) {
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
    func warmSkipTargets() {
        guard mode == .native, let item = player.currentItem, item.status == .readyToPlay,
              candidateIndex < candidates.count else { return }
        let url = candidates[candidateIndex]
        let d = item.duration.seconds
        guard !url.isFileURL, d.isFinite, d > 60 else { return }
        let now = currentTime
        let headers = VideoWarmup.headers
        for s in playSkips where s.to > now + 30 && s.to < d - 5 && !warmedSpots.contains(Int(s.to)) {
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
        guard Prefs.skipOpening, t.isSupported else { return nil }
        var marks = siteSkips(t).filter(\.atStart)
        if !marks.contains(where: { $0.from <= 2 }) {
            // Kept with a file on the phone: the bases aren't waited for.
            let saved = await MainActor.run { SkipsAhead.saved(episode.id, t) }
            // Usually known already (asked while the previous episode ran).
            let found = saved != nil ? nil : await withTimeout(0.4) {
                await OpenSkips.shared.segments(anime: anime, episode: episode, target: t, kodikCandidates: kodiks)
            }
            // What the sound found for this dub, often while the previous episode ran.
            let heard = await SkipDetector.shared.cached(episode: episode.id, translation: t) ?? []
            marks = combine(marks + heard + (saved ?? []) + (found ?? [])).filter { $0.atStart && byItself($0) }
        }
        var spot = 0.0
        var used: [SkipSegment] = []
        for s in marks.sorted(by: { $0.from < $1.from }) where s.from <= spot + 2 && s.to > spot {
            spot = s.to
            used.append(s)
        }
        return spot > 5 ? (spot, used) : nil
    }

    /// Where the ending starts in a Kodik dub: without it an episode left in
    /// its ending looked unfinished.
    func findKodikEnding(_ t: Translation) {
        guard t.ending == nil else { return }
        let ep = episode, anime = anime, kodiks = kodikTranslations
        let known = Store.shared.progress[ep.id]?.duration ?? 0
        Task {
            let found = await OpenSkips.shared.segments(anime: anime, episode: ep, target: t, kodikCandidates: kodiks, duration: known)
            // Kodik's marks are hints for the skips; its own dub's ending
            // still says where watching ends.
            var from = Self.ownMarks(found).first(where: { $0.kind == .ending })?.from
            if from == nil {
                from = await OpenSkips.shared.kodikEnding(episodeId: ep.id, target: t, candidates: kodiks, duration: known)
            }
            guard let from, current == t, episode.id == ep.id else { return }
            kodikEnding = from
        }
    }

    /// Skipped without asking, by the settings: a hint too.
    func skipsByItself(_ s: SkipSegment) -> Bool { Self.byItself(s) }

    /// How long «Ищу» may stay on the «Пропуски» card.
    nonisolated static let searchLimit: Double = 120

    nonisolated static func byItself(_ s: SkipSegment) -> Bool {
        // Every mark on the line, wherever it came from: the switch decides.
        switch s.kind {
        case .recap: return Prefs.skipRecap
        case .intro, .opening: return Prefs.skipOpening
        case .ending, .outro: return Prefs.skipEnding
        }
    }

    /// One list from the marks of every source. What this dub's sound found
    /// is exact about where the shared part is, a recap marked elsewhere
    /// tells where in it the opening ends; a hint under an exact mark goes.
    /// What the sound found wins its part of the episode: a mark of the
    /// bases for the same part (the opening, or the ending) is dropped. The
    /// bases fill only the parts the sound found nothing for, and a recap,
    /// which the sound can't tell.
    nonisolated static func soundFirst(_ sound: [SkipSegment], _ bases: [SkipSegment]) -> [SkipSegment] {
        func part(_ k: SkipSegment.Kind) -> Int {
            // The dub studio's own splashes are parts of their own.
            switch k {
            case .opening: return 0
            case .ending: return 1
            case .recap: return 2
            case .intro: return 3
            case .outro: return 4
            }
        }
        let heard = Set(sound.map { part($0.kind) }).subtracting([2])
        return sound + bases.filter { !heard.contains(part($0.kind)) }
    }

    nonisolated static func combine(_ list: [SkipSegment]) -> [SkipSegment] {
        // Saved before 2.54.5, a broken recap could cover the whole episode.
        let list = list.filter(SkipSegment.plausible)
        var sure = list.filter { !$0.isHint }
        let hints = list.filter(\.isHint)
        for r in hints where r.kind == .recap {
            guard let i = sure.firstIndex(where: { ($0.kind == .opening || $0.kind == .intro)
                && r.from > $0.from + 20 && r.from < $0.to - 5 }) else { continue }
            let o = sure[i]
            sure[i] = SkipSegment(kind: o.kind, from: o.from, to: r.from, source: o.source)
            sure.append(SkipSegment(kind: .recap, from: r.from, to: max(o.to, r.to),
                                    source: [o.source ?? "звук", r.source ?? "базы"].joined(separator: " и ")))
        }
        let kept = hints.filter { h in
            !sure.contains { min($0.to, h.to) - max($0.from, h.from) > 2 }
        }
        var out: [SkipSegment] = []
        for h in kept where !out.contains(where: { min($0.to, h.to) - max($0.from, h.from) > 2 }) { out.append(h) }
        return single(sure + out)
    }

    /// One mark for one part: of two of a kind that lie on each other the
    /// surer stays. Episodes saved before 2.56.3 kept a base's marks and the
    /// sound's side by side. Parts of a kind apart from each other (the song
    /// and the preview's ending in One Piece) are not doubles.
    nonisolated static func single(_ list: [SkipSegment]) -> [SkipSegment] {
        func trust(_ s: SkipSegment) -> Int {
            if s.isHint { return 4 }
            guard let src = s.source, src != "звук" else { return 3 }
            if src == "сайт" { return 0 }
            return src.hasPrefix("звук") ? 2 : 1
        }
        var out: [SkipSegment] = []
        for s in list.sorted(by: { (trust($0), $1.to - $1.from, $0.from) < (trust($1), $0.to - $0.from, $1.from) })
        where !out.contains(where: { $0.kind == s.kind && min($0.to, s.to) - max($0.from, s.from) > 2 }) {
            out.append(s)
        }
        return out.sorted { $0.from < $1.from }
    }

    static func siteSkips(_ t: Translation) -> [SkipSegment] {
        var out: [SkipSegment] = []
        if let op = t.opening, op.to > op.from { out.append(SkipSegment(kind: .opening, from: op.from, to: op.to, source: "сайт")) }
        if let ed = t.ending, ed.to > ed.from { out.append(SkipSegment(kind: .ending, from: ed.from, to: ed.to, source: "сайт")) }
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
        let hasEnd = site.contains { !$0.atStart }
        // At the start, anything that doesn't cover the site's own marks
        // (an opening before the title card the site marks).
        let extra = found.filter { s in
            s.atStart ? !site.contains { $0.atStart && min($0.to, s.to) - max($0.from, s.from) > 5 } : !hasEnd
        }
        if !extra.isEmpty {
            skips = Self.combine(site + extra)
            if let at = settledAt, Date().timeIntervalSince(at) > 4 { warmSkipTargets() }
        }
        skipStatus = extra.isEmpty && site.isEmpty ? .nothing(problem ?? "общего звука с соседними сериями нет") : .found
    }

    /// The marks of the dub that plays, in either player. Ones a base has
    /// for this very dub (the site, Kodik's page of it, AniLibria for its own
    /// release) are taken as they are. What none has is looked for in this
    /// dub's own sound. Another dub's or release's marks are only hints
    /// until that sound checks them: on One Piece they came out right for
    /// one dub and off for another.
    /// «Пересчитать»: this episode's marks in this dub are forgotten, the
    /// ones kept with its file too, and looked for anew.
    func recountSkips() {
        guard let t = current, skipStatus != .searching else { return }
        log("Пропуски: пересчёт, серия \(episode.number), \(t.team)")
        let id = episode.id, slug = anime.slug
        DownloadManager.shared.forgetSkips(id)
        SmartCache.shared.forgetSkips(id)
        skipStatus = .searching
        Task { @MainActor in
            await SkipDetector.shared.forget(episode: id, translation: t)
            await OpenSkips.shared.forget(slug: slug, episodeId: id)
            // UI tests: a search long enough to see the list while it looks.
            if ProcessInfo.processInfo.arguments.contains("-UITestSlowSkips") { try? await Task.sleep(for: .seconds(4)) }
            guard current?.id == t.id, episode.id == id else { return }
            findSkips(t, fresh: true)
        }
    }

    func findSkips(_ t: Translation, fresh: Bool = false) {
        relearnFixes(t)
        let site = Self.siteSkips(t)
        skips = site
        if !site.isEmpty { log("Метки сайта (\(t.team)): \(SkipDetector.describe(site))") }
        let hasStart = site.contains { $0.atStart }
        let hasEnd = site.contains { !$0.atStart }
        // Any dub in either player: AnimeLib's or Kodik's file in the app's player.
        guard t.isSupported else { skipStatus = .none; return }
        let token = loadToken
        if hasStart && hasEnd {
            skipStatus = .site
            Task { await self.findNextSkips(t, token: token) }
            return
        }
        // Found ahead and kept with the file: on the line at once. Kept ones
        // found without internet, by an older search or missing a part are
        // looked for again while there is internet, the file's too.
        // Recounted: what was kept doesn't stand in for the search.
        let saved = fresh ? nil : SkipsAhead.saved(episode.id, t)
        let stale = SkipsAhead.savedStale(episode.id, t)
        let ready = saved.map { (SkipsAhead.isWhole(site + $0) && !stale) || !SiteSync.shared.online } ?? false
        if stale, SiteSync.shared.online, DownloadManager.shared.local(episode.id) != nil {
            DownloadManager.shared.findMissingSkips(episode.id)
        }
        skipStatus = .searching
        if let saved, ready || !saved.isEmpty {
            log("Метки, найденные заранее (серия на телефоне): \(saved.isEmpty ? "нет" : SkipDetector.describe(saved))")
            applySkips(saved, problem: nil, site: site, token: token, translation: t)
        }
        Task(priority: .userInitiated) { @MainActor in
            if !ready { await self.searchSkips(t, site: site, saved: saved ?? [], token: token) }
            // The next episode's, while this one plays.
            await self.findNextSkips(t, token: token)
        }
    }

    /// The user's parts of this episode: learnt again if a newer search
    /// dropped what was learnt from them.
    private func relearnFixes(_ t: Translation) {
        let fixes = SkipFixes.shared.fixes(episode: episode.id, team: SkipDetector.teamKey(t))
        guard !fixes.isEmpty else { return }
        let slug = anime.slug, list = episodes, ep = episode
        Task {
            for f in fixes {
                guard let from = f.from, let to = f.to else { continue }
                let mark = SkipSegment(kind: f.kind, from: from, to: to, source: SkipFixes.source)
                await SkipDetector.shared.learn(fix: mark, slug: slug, episodes: list, episode: ep, translation: t, again: true)
            }
        }
    }

    private func searchSkips(_ t: Translation, site: [SkipSegment], saved: [SkipSegment], token: UUID) async {
        let ep = episode
        let titleAnime = anime
        let slug = anime.slug
        // Started from the phone: Kodik's dubs, whose pages have marks, come after.
        if let dubsComing { _ = await withTimeout(3) { await dubsComing.value } }
        guard token == loadToken, current?.id == t.id else { return }
        let list = episodes
        let kodiks = kodikTranslations
        let bases = !SiteSync.shared.online ? [] : await OpenSkips.shared.segments(
            anime: titleAnime, episode: ep, target: t, kodikCandidates: kodiks, duration: self.duration
        )
        var own = Self.ownMarks(bases)
        guard token == self.loadToken, self.current?.id == t.id else { return }
        #if DEBUG
        // Checks the sound search where every base has marks.
        if UserDefaults.standard.bool(forKey: "debugNoBases") { own = [] }
        #endif
        if !own.isEmpty { log("Метки этой озвучки из баз: \(SkipDetector.describe(own))") }
        // What was found ahead only fills what the bases and the sound found
        // now have nothing for: it may be older than them.
        func filled(_ list: [SkipSegment]) -> [SkipSegment] { Self.soundFirst(list, Self.ownMarks(saved)) }
        // Another release's marks are on the line at once, as hints, until
        // this dub's sound says where its parts are.
        let hints = bases.filter(\.isHint)
        func withHints(_ list: [SkipSegment]) -> [SkipSegment] { Self.combine(list + hints) }
        let early = withHints(filled(own))
        if !early.isEmpty { self.applySkips(early, problem: nil, site: site, token: token, translation: t) }
        let all = site + own
        if all.contains(where: \.atStart) && all.contains(where: { !$0.atStart }) { return }

        guard Prefs.detectSkips else {
            if self.skips.isEmpty { self.skipStatus = .nothing("для этой озвучки меток в базах нет") }
            return
        }
        // Another release's marks, only where this dub's own say it is cut the same.
        let length = self.duration
        func checked(_ ours: [SkipSegment]) -> [SkipSegment] {
            let found = Self.verified(bases, by: site + ours, length: length)
            if !found.isEmpty {
                log("Метки баз, сверенные по звуку: \(SkipDetector.describe(found))")
            } else if bases.contains(where: \.isHint) {
                log("Метки баз не совпали со звуком этой озвучки: \(SkipDetector.describe(bases.filter(\.isHint)))")
            }
            return filled(Self.withChecked(ours, found))
        }
        // Never searching for ever: past the limit it says so, and what is
        // found later still comes to the line.
        let limit = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.searchLimit * 1_000_000_000))
            guard !Task.isCancelled, token == self.loadToken, self.current?.id == t.id, self.skipStatus == .searching else { return }
            log("Пропуски: за \(Int(Self.searchLimit / 60)) мин по звуку не нашлось, ищу дальше")
            self.skipStatus = .nothing("за \(Int(Self.searchLimit / 60)) мин не нашлось, ищу дальше")
        }
        defer { limit.cancel() }
        if let known = await SkipDetector.shared.cached(episode: ep.id, translation: t) {
            let why = await SkipDetector.shared.problem(episode: ep.id, translation: t)
            self.applySkips(checked(Self.ownFirst(own, known)), problem: why, site: site, token: token, translation: t)
        } else {
            // At once: a known opening needs only the first 1.5 min of sound.
            // The episode on screen: its neighbours' sound goes first too.
            let found = await Mp4Audio.$onScreen.withValue(true) { await SkipDetector.shared.segments(
                slug: slug, anime: titleAnime, episodes: list, episode: ep, translation: t, durationHint: self.duration
            ) { partial in
                Task { @MainActor in
                    self.applySkips(withHints(filled(Self.ownFirst(own, partial))), problem: nil, site: site, token: token, translation: t)
                }
            } }
            let why = await SkipDetector.shared.problem(episode: ep.id, translation: t)
            self.applySkips(found.map { checked(Self.ownFirst(own, $0)) }, problem: why, site: site, token: token, translation: t)
        }
    }

    /// The next episode's marks, found while this one plays, so that it
    /// opens with them. One on the phone keeps them with its file.
    private func findNextSkips(_ t: Translation, token: UUID) async {
        guard token == loadToken, Prefs.detectSkips, SiteSync.shared.online, let nextEp = next else { return }
        await SmartCache.shared.playerFirst()
        guard token == loadToken else { return }
        SmartCache.shared.findMissingSkips()
        if DownloadManager.shared.local(nextEp.id) != nil { return DownloadManager.shared.findMissingSkips(nextEp.id) }
        guard SkipsAhead.saved(nextEp.id, t) == nil,
              let r = try? await SitePriority.background({ try await API.shared.episode(nextEp.id) }),
              let same = SkipDetector.same(as: t, in: r.translations)
        else { return }
        // The bases first: the sound is read only for what they lack.
        let bases = await OpenSkips.shared.segments(anime: anime, episode: nextEp, target: same,
                                                    kodikCandidates: r.translations.filter(\.isKodik))
        guard token == loadToken, !SkipsAhead.isWhole(Self.siteSkips(same) + Self.ownMarks(bases)) else { return }
        await SkipsAhead.inTurn {
            _ = await SkipDetector.shared.segments(slug: self.anime.slug, anime: self.anime, episodes: self.episodes,
                                                   episode: nextEp, translation: same)
        }
    }

    /// Only this dub's marks: another release's (AniSkip, another dub's
    /// Kodik page) come as hints and are dropped.
    nonisolated static func ownMarks(_ list: [SkipSegment]) -> [SkipSegment] {
        list.filter { !$0.isHint }
    }

    /// The bases' marks of this dub win their part of the episode; the
    /// sound fills the parts they don't have.
    nonisolated static func ownFirst(_ own: [SkipSegment], _ sound: [SkipSegment]) -> [SkipSegment] {
        soundFirst(own, ownMarks(sound))
    }

    /// Another release's marks (AniSkip, Anime-Skip and the like), checked
    /// by this dub's own marks: a base whose opening ends, ending begins, or
    /// recap begins within 6 s of where this file's opening or ending does is
    /// cut like it, and all its marks are taken, moved as much. A base that matches nothing is
    /// left out.
    nonisolated static func verified(_ bases: [SkipSegment], by ours: [SkipSegment], length: Double) -> [SkipSegment] {
        let heard = ownMarks(ours)
        let others = bases.filter(\.isHint)
        var out: [SkipSegment] = []
        for source in Set(others.map { $0.source ?? "" }).sorted() {
            let marks = others.filter { ($0.source ?? "") == source }
            var shifts: [Double] = []
            for m in marks {
                if m.kind == .opening, let o = heard.first(where: { $0.kind == .opening && abs($0.to - m.to) <= 6 }) {
                    shifts.append(o.to - m.to)
                }
                if m.kind == .ending, let e = heard.first(where: { $0.kind == .ending && abs($0.from - m.from) <= 6 }) {
                    shifts.append(e.from - m.from)
                }
                // A recap begins right where the opening heard ends (One Piece).
                if m.kind == .recap, let o = heard.first(where: { $0.kind == .opening && abs($0.to - m.from) <= 6 }) {
                    shifts.append(o.to - m.from)
                }
            }
            guard !shifts.isEmpty else { continue }
            let shift = shifts.reduce(0, +) / Double(shifts.count)
            for m in marks {
                let from = max(0, m.from + shift)
                let to = length > 0 ? min(length, m.to + shift) : m.to + shift
                guard to - from >= 5 else { continue }
                // Checked by this file's sound: this dub's own now.
                out.append(SkipSegment(kind: m.kind, from: from, to: to,
                                       source: source.isEmpty ? "звук" : "звук · \(source)"))
            }
        }
        return out
    }

    /// This dub's own marks first; a checked base adds what they lack: a
    /// recap (the opening heard up to where the recap begins), or a part
    /// where nothing was found (the song before the preview).
    nonisolated static func withChecked(_ ours: [SkipSegment], _ checked: [SkipSegment]) -> [SkipSegment] {
        var out = ours
        for c in checked {
            if c.kind == .recap {
                // The sound heard only the part the neighbours share: the
                // checked base tells where the whole recap ends.
                if let i = out.firstIndex(where: { $0.kind == .recap }) {
                    let r = out[i]
                    if min(r.to, c.to) - max(r.from, c.from) > 0 {
                        out[i] = SkipSegment(kind: .recap, from: min(r.from, c.from), to: max(r.to, c.to), source: r.source ?? c.source)
                    }
                    continue
                }
                if let i = out.firstIndex(where: { $0.kind == .opening && c.from > $0.from + 20 && c.from < $0.to - 5 }) {
                    let o = out[i]
                    out[i] = SkipSegment(kind: o.kind, from: o.from, to: c.from, hint: o.hint, source: o.source)
                }
                out.append(c)
            } else if !out.contains(where: { min($0.to, c.to) - max($0.from, c.from) > 5 }) {
                out.append(c)
            }
        }
        return out.sorted { $0.from < $1.from }
    }

    func tick(_ t: Double) {
        guard t.isFinite, mode == .native else { return }
        playerTime = t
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

        let inside = playSkips.first { t >= $0.from && t < $0.to - 1 }
        setActiveSkip(inside)
        if let s = inside, skipsByItself(s), !autoSkipped.contains(s) {
            autoSkipped.insert(s)
            log("Пропускаю \(s.kind.rawValue): \(Timecode.display(s.from))–\(Timecode.display(s.to))")
            skip(s, auto: true)
        }

        record(force: false)
        watchData()

        // Only after a few seconds of real playback at the new spot, so a
        // resume or a seek doesn't count as watching.
        let settled = settledAt.map { Date().timeIntervalSince($0) > 8 } ?? false
        if settled, !unmarkedAtEnd, WatchRule.isFinished(position: t, duration: d, endingStart: endingStart),
           !markedViewed.contains(episode.id) {
            markedViewed.insert(episode.id)
            if manualWatched == false { manualWatched = nil }
            if autoplay { SmartCache.shared.watched(anime: anime, episodes: episodes, episode: episode) }
            if Prefs.markViewed, Auth.shared.isLoggedIn, let animeId, let cur = current {
                log("Отмечаю серию \(episode.number) просмотренной на сайте: \(Timecode.display(t)) из \(Timecode.display(d))")
                SiteSync.shared.markViewed(animeId: animeId, translationId: cur.id, slug: anime.slug)
            }
        }
    }

    func record(force: Bool) {
        // Made ready ahead of time or kept after closing: nothing was watched.
        // Marked watched by hand: the spot no longer moves the record back.
        guard autoplay, manualWatched != true, !waitsForSpot else { return }
        if followed {
            guard isPlaying else { return }
            followed = false
        }
        let pos: Double
        let dur: Double
        switch mode {
        case .native:
            pos = currentTime
            dur = duration
        default:
            return
        }
        guard dur > 0, pos > 0 else { return }
        if unmarkedAtEnd {
            guard !WatchRule.isFinished(position: pos, duration: dur, endingStart: endingStart) else { return }
            unmarkedAtEnd = false
        }
        if let from = notBegunAt {
            guard abs(pos - from) >= 30 else { return }
            notBegunAt = nil
            log("Серия \(episode.number): смотрят дальше — тайтл снова начат")
        }
        guard force || Date().timeIntervalSince(lastRecord) > 5 else { return }
        // Several jumps in a row are saved as one.
        let force = force || savesAfterJump
        savesAfterJump = false
        let save = force || Date().timeIntervalSince(lastSave) > 20
        lastRecord = Date()
        if save { lastSave = Date() }
        saveSpot(pos, dur, force: force, save: save, ending: endingStart)
    }

    /// The app went to the background: the spot goes to the site, and the
    /// system gives it the time to get there.
    func saveOnLeaving() {
        guard isPlaying else { return }
        record(force: true)
        let slug = anime.slug, app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard task != .invalid else { return }
            app.endBackgroundTask(task)
            task = .invalid
        }
        task = app.beginBackgroundTask { end() }
        Task {
            await SiteSync.shared.sent(slug)
            end()
        }
    }

    var isRewatch: Bool {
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
    func saveSpot(_ pos: Double, _ dur: Double, force: Bool, save: Bool, ending: Double?) {
        let again = isRewatch
        Store.shared.record(anime: anime, episode: episode, position: pos, duration: dur, force: save,
                            endingStart: ending, history: !again)
        guard !again else { return }
        SiteSync.shared.push(anime: anime, episode: episode, next: next, position: pos, duration: dur,
                             translation: current, force: force, endingStart: ending)
    }

    /// Where this episode's ending starts, from any source the player has.
    var endingStart: Double? {
        if current?.isKodik == true { return current?.ending?.from ?? kodikEnding }
        return skips.first(where: { $0.kind == .ending && !$0.isHint })?.from ?? current?.ending?.from
    }
}
