import AVFoundation
import AVKit
import Foundation

/// Opening the video: the servers one by one, stalls, a dropped network.
extension PlayerModel {
    /// From the press to the first moving picture.
    var opening: Bool {
        guard autoplay, !stopped, !cutOff else { return false }
        return switch mode {
        case .loading: true
        case .native: settledAt == nil || (waitingFirstFrame && !held)
        default: false
        }
    }

    /// Everything loaded in the background goes by this player from now on:
    /// it stops while the episode opens or is short of data.
    func comesFirst() {
        guard autoplay else { return }
        stopped = false
        SmartCache.shared.playerNeed = { [weak self] in
            guard let self, !self.stopped else { return (60, false) }
            if self.opening { return (0, true) }
            guard self.mode == .native, let item = self.player.currentItem else { return (60, false) }
            let ahead = VideoWarmup.buffered(item)
            let left = self.duration > 0 ? self.duration - self.currentTime : 60
            let waiting = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            return (min(ahead + (left < 20 ? 20 : 0), 600), waiting || ahead < min(self.playsKodikDirect ? 30 : 12, left - 1))
        }
        SmartCache.shared.playerOpens()
    }

    /// The servers in the order to try them: all are asked at once, the
    /// first with a right answer goes first. One opened ahead doesn't wait.
    func quickest(_ urls: [URL]) async -> [URL] {
        guard urls.count > 1 else { return urls }
        let asked = ServerRace(urls)
        race = asked
        if let ready = VideoWarmup.shared.ready(urls) { return [ready] + urls.filter { $0 != ready } }
        let began = Date()
        guard let best = await asked.first() else {
            log("Ни один из серверов (\(urls.count)) не отдал начало файла за \(VideoWarmup.ms(since: began)) мс")
            return urls
        }
        log("Спросил все серверы сразу (\(urls.count)): первым ответил \(best.url.host ?? "?"), \(best.ms) мс\(best.layout)")
        VideoWarmup.shared.noteWinner(best)
        return asked.order(urls)
    }

    func startCandidate() {
        guard candidateIndex < candidates.count else {
            // Kodik's link ran out: a new one, unless there is no internet.
            if SiteSync.shared.online || !networkFailed, mayRenewLink {
                renewKodikLink("видео не открылось", paused: openPaused)
                return
            }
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
                    let again = await self.quickest(self.candidates)
                    guard token == self.loadToken else { return }
                    self.candidates = again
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
                    let urls = await self.quickest(await API.shared.videoURLs(t, lower))
                    guard token == self.loadToken, self.current == t else { return }
                    self.candidates = urls
                    self.candidateIndex = 0
                    self.startCandidate()
                }
                return
            }
            if let t = current, t.isKodik, SiteSync.shared.online {
                let at = spotNow
                if !kodikReopened {
                    log("Видео Kodik не открылось в плеере приложения, прошу новую ссылку")
                    kodikReopened = true
                    Task { await play(t, at: at > 5 ? at : nil) }
                } else {
                    kodikFailed(at: at > 5 ? at : nil)
                }
                return
            }
            Task { await EpisodeThumbnails.shared.setPaused(false) }
            mode = .message(SiteSync.shared.online
                ? "Видео не загрузилось. Попробуйте другую озвучку или качество."
                : "Нет интернета. Доступны только скачанные серии.")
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
            buffer = pre.buffer
            playerTime = pre.start ?? 0
            log("Серия уже в буфере заранее: \(String(format: "%.1f", pre.buffer.buffered(from: playerTime))) с видео")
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
                asset = StreamCache.asset(meta.translation.isKodik ? KodikStream.file(url) ?? url : url,
                                          meta: meta, headers: VideoWarmup.headers,
                                          others: candidateIndex + 1 < candidates.count || race?.refused(url) == true,
                                          renew: Self.kodikRenewal(meta))
            } else {
                asset = VideoWarmup.makeAsset(url)
            }
            item = AVPlayerItem(asset: asset)
            buffer = BufferWatch(item)
            playerTime = 0
        }
        candidateStarted = Date()
        loadedEnd = -1
        grewAt = Date()
        // Ordinary stereo: no spatial audio and no head tracking.
        item.allowedAudioSpatializationFormats = []
        waitingFirstFrame = autoplay
        if autoplay { StreamCache.opened(item.asset) }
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
        if pendingSeek == nil, autoplay, !openPaused, !held { player.play() }
    }

    static let networkRounds = 3

    private func streamOffReason() -> String {
        if forceDirect { return "AirPlay" }
        if player.isExternalPlaybackActive { return "AirPlay" }
        if offlineItem != nil { return "скачана" }
        if current == nil || quality == nil { return "нет озвучки" }
        if current?.isKodik == true, kodikDirect || candidates[safe: candidateIndex].flatMap(KodikStream.file) == nil { return "Kodik" }
        return SmartCache.shared.whyNoStream
    }

    private func streamMeta(_ url: URL) -> StreamMeta? {
        guard !url.isFileURL, !forceDirect, !player.isExternalPlaybackActive, offlineItem == nil,
              let t = current, !t.isKodik || (!kodikDirect && KodikStream.file(url) != nil),
              let q = quality, SmartCache.shared.streamAllowed else { return nil }
        return StreamMeta(episodeId: episode.id, translationId: t.id, quality: q, slug: anime.slug,
                          animeTitle: anime.title, episodeNumber: episode.number, team: t.team, translation: t)
    }

    /// How the cache gets a new address of a Kodik episode's file.
    static func kodikRenewal(_ m: StreamMeta) -> (@Sendable () async -> URL?)? {
        guard m.translation.isKodik, let page = m.translation.src.flatMap({ URL.lib($0) }) else { return nil }
        let q = m.quality
        return { await PlayerModel.kodikLinks(page, true)?[q].flatMap(KodikStream.file) }
    }

    /// Kodik's file doesn't come through the cache: its stream is opened the
    /// plain way, from the same spot. False: it already plays so.
    private func openKodikDirect(_ why: String) -> Bool {
        guard current?.isKodik == true, StreamCache.isStream(player.currentItem?.asset) else { return false }
        log("Kodik: через кэш не пошло (\(why)), открываю напрямую")
        kodikDirect = true
        if settledAt != nil, pendingSeek == nil {
            pendingSeek = spotNow
            openPaused = pausedByHand
        }
        settledAt = nil
        startCandidate()
        return true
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
            if self.current?.isKodik == true, StreamCache.isStream(self.player.currentItem?.asset) {
                // The cache tries one connection after another by itself.
                guard waited > 0 else { return self.watchCandidate(item, index: index, waited: 5) }
                self.kodikDirect = true
                self.renewKodikLink("не открылась за 10 с", paused: !self.autoplay || self.openPaused)
                return
            }
            let host = self.candidates[index].host ?? "?"
            let rest = Array(self.candidates[(index + 1)...])
            let token = self.loadToken
            // Known from the opening; otherwise all are asked now, this one too.
            var answered = self.race?.good.filter { rest.contains($0.url) && !self.leftSlow.contains($0.url) } ?? []
            var alive = false
            if answered.isEmpty {
                let slow = self.candidates[index]
                let again = ServerRace([slow] + rest)
                _ = await again.first(within: 2.5)
                answered = again.good.filter { $0.url != slow && !self.leftSlow.contains($0.url) }
                alive = again.good.contains { $0.url == slow }
                if token == self.loadToken { self.race = again }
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
                self.leftSlow.insert(self.candidates[index])
                self.candidates = Array(self.candidates[..<index]) + ok + [self.candidates[index]]
                self.candidateIndex = index
                self.startCandidate()
            } else if total < 25 {
                // It answers a new request while the first one hangs.
                if alive { StreamCache.askAgain(self.candidates[index]) }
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
    func bufferState() -> String {
        guard let item = player.currentItem else { return "нет видео" }
        let now = item.currentTime().seconds
        let ranges = item.loadedTimeRanges.map(\.timeRangeValue)
            .map { "\(Int($0.start.seconds))–\(Int($0.end.seconds))" }.joined(separator: ", ")
        return "стоит на \(Int(now)), загружено \(ranges.isEmpty ? "ничего" : ranges)"
    }

    /// A stall that doesn't end: when nothing more arrives for 8 s (for
    /// Kodik 4 s, counted from before the stall), the
    /// connection is taken as dead and the video is opened again from the
    /// same spot (the second time on another server that has the file).
    /// Before, the player could wait forever on a dropped connection.
    func watchStall() {
        stallWatch?.cancel()
        let item = player.currentItem
        let token = loadToken
        let kodik = playsKodikDirect
        var lastEnd = kodik ? loadedEnd : -1.0
        var still = kodik ? min(2, Date().timeIntervalSince(grewAt)) : 0.0
        stallWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled, token == self.loadToken,
                      let item, item === self.player.currentItem else { return }
                // Running again, or paused by hand: nothing to do.
                guard self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
                    if self.player.timeControlStatus == .playing { log("Видео снова идёт (\(self.bufferState()))") }
                    return
                }
                let end = kodik ? Self.loadedEnd(item) : item.loadedTimeRanges.map { $0.timeRangeValue.end.seconds }.max() ?? 0
                if end > lastEnd + 0.1 {
                    lastEnd = end
                    still = 0
                    continue
                }
                still += 2
                guard still >= (kodik ? 4 : 8) else { continue }
                self.reopenAfterStall()
                return
            }
        }
    }

    private func reopenAfterStall() {
        guard mode == .native, candidateIndex < candidates.count else { return }
        if mayRenewLink {
            renewKodikLink("видео стоит, данные не идут", paused: false)
            return
        }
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
                let asked = ServerRace(rest)
                _ = await asked.first(within: 3)
                let ok = asked.good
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
    func afterStart(_ item: AVPlayerItem) {
        Task { await EpisodeThumbnails.shared.setPaused(false) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, item === self.player.currentItem else { return }
            item.preferredForwardBufferDuration = self.bufferAhead
            self.player.automaticallyWaitsToMinimizeStalling = true
            // All that is for later waits until this episode has enough ahead.
            await SmartCache.shared.playerFirst()
            guard item === self.player.currentItem else { return }
            self.warmSkipTargets()
            if self.autoplay {
                SmartCache.shared.plan(anime: self.anime, animeId: self.animeId, episodes: self.episodes, current: self.episode)
            }
            if self.autoplay, let nextEp = self.next {
                // The next episode's marks first: they say where it starts,
                // then its video is read up to that spot, paused.
                let nextAnime = self.anime
                let curTeam = self.current
                Task {
                    if let r = try? await SitePriority.background({ try await API.shared.episode(nextEp.id) }) {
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

    func statusChanged(_ item: AVPlayerItem) {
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
                        self.playerTime = self.currentTime
                        log("Перемотка на \(Timecode.display(target)): \(done ? "готово" : "прервана"), сейчас \(Timecode.display(self.playerTime)); видео через \(String(format: "%.1f", Date().timeIntervalSince(self.openedAt))) с")
                        self.settledAt = Date()
                        // Made ready ahead of time: it waits, paused, at the
                        // spot, with its first seconds read.
                        if self.autoplay, !self.openPaused, !self.held { self.player.play() } else { self.prerollPaused() }
                        self.openPaused = false
                        self.afterStart(item)
                    }
                }
            } else {
                settledAt = Date()
                log("Видео готово через \(String(format: "%.1f", Date().timeIntervalSince(openedAt))) с")
                if autoplay, !openPaused, !held { player.play() } else { prerollPaused() }
                openPaused = false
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
                    let urls = await self.quickest(await API.shared.videoURLs(t, q))
                    guard token == self.loadToken, self.current == t else { return }
                    self.candidates = urls
                    self.candidateIndex = 0
                    self.startCandidate()
                }
                return
            }
            if let e = item.error as NSError?, !Self.isNetwork(e), openKodikDirect(e.localizedDescription) { return }
            let cached = SmartCache.shared.wholeFile(episode.id)
            if current?.isKodik == true, offlineItem != nil || cached != nil && cached == candidates[safe: candidateIndex] {
                if offlineItem == nil { SmartCache.shared.remove(episode.id) }
                log("Скачанный файл не открылся, беру видео у Kodik")
                offlineItem = nil
                renewKodikLink("файл на телефоне не открылся", paused: !autoplay || openPaused)
                return
            }
            // Every server was tried already and the next round is on its way.
            guard candidateIndex < candidates.count else { return }
            if let e = item.error as NSError?, Self.isNetwork(e) { networkFailed = true }
            // Broke off on the way: the next try goes on from the same spot.
            if settledAt != nil, pendingSeek == nil {
                pendingSeek = spotNow
                openPaused = pausedByHand
            }
            if candidateIndex < candidates.count { VideoWarmup.shared.forget(candidates[candidateIndex].host) }
            candidateIndex += 1
            // Next, a server that has already said it has the file.
            if let race { candidates = candidates[..<candidateIndex] + race.order(Array(candidates[candidateIndex...])) }
            startCandidate()
        default:
            break
        }
    }
}
