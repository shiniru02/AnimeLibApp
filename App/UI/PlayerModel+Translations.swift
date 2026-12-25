import AVFoundation
import AVKit
import Foundation

/// Dubs, qualities and subtitles.
extension PlayerModel {
    // MARK: Translations and quality

    func select(_ t: Translation) async {
        guard t != current else { return }
        Store.shared.setTeam(t, for: anime.slug)
        translations = TranslationPicker.sorted(translations, slug: anime.slug)
        let position = currentTime
        await play(t, at: position > 5 ? position : nil)
    }

    func setQuality(_ q: Int) async {
        guard let t = current, q != quality else { return }
        UserDefaults.standard.set(q, forKey: Prefs.Key.quality)
        await play(t, at: currentTime, quality: q)
    }

    func play(_ t: Translation, at position: Double?, quality wanted: Int? = nil,
                      tried: Set<Translation> = []) async {
        current = t
        let request = UUID()
        playRequest = request
        race = nil
        leftSlow = []
        comesFirst()
        kodikEnding = nil
        if t.isKodik { findKodikEnding(t) }
        skips = []
        setActiveSkip(nil)
        skipStatus = .none
        cues = []
        setSubtitle(nil)
        statusObservation = nil
        cutOff = false
        openPaused = false

        // On the phone already: no need to ask Kodik for links.
        // Another dub or quality picked on pause plays, as any newly opened video.
        held = false
        let saved = DownloadManager.shared.local(episode.id).flatMap { $0.translation.id == t.id ? $0 : nil }
        let kodikSaved = t.isKodik ? saved.flatMap { d in wanted == nil || wanted == d.quality ? d : nil } : nil
        // The same for one kept whole by «Умное воспроизведение».
        let kodikCached = t.isKodik && kodikSaved == nil ? SmartCache.shared.kodikQuality(episode.id, t, wanted: wanted) : nil
        let kodikHere = kodikSaved?.quality ?? kodikCached
        kodikDirect = false
        kodikQualities = kodikHere.map { [$0] } ?? []
        var kodikStream: (quality: Int, url: URL)?
        if t.isKodik, kodikHere == nil, let src = t.src, let url = URL.lib(src) {
            let token = loadToken
            // Kodik's video files, played here like AnimeLib's; its web
            // player only when they can't be had.
            if !kodikWebOnly, let links = await Self.kodikLinks(url, false), !links.isEmpty {
                guard token == loadToken, request == playRequest else { return }
                let have = links.keys.sorted(by: >)
                let limit = Prefs.streamQuality
                let q = wanted.flatMap { w in have.first { $0 == w } }
                    ?? (limit == 0 ? have.first : (have.first { $0 <= limit } ?? have.last))!
                kodikQualities = have
                kodikStream = (q, links[q]!)
                log("Kodik: \(t.team) · \(t.typeLabel) · \(q)p в плеере приложения")
            }
        }
        if t.isKodik, kodikHere == nil, kodikStream == nil, !kodikWebOnly, Self.isAway {
            // iOS cuts requests of an app in the background: not Kodik's fault.
            log("Kodik: приложение свёрнуто, ссылка не получена — открою при возврате")
            cutOff = true
            cutOffSpot = position
            return
        }
        if t.isKodik, kodikHere == nil, kodikStream == nil, let src = t.src, let url = URL.lib(src) {
            player.pause()
            player.replaceCurrentItem(with: nil)
            quality = nil
            log("Kodik: \(t.team) · \(t.typeLabel) · веб-плеер Kodik")
            let token = loadToken
            mode = .loading
            if !(await Self.kodikPageWorks(url)) {
                guard token == loadToken, request == playRequest else { return }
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
            guard token == loadToken, request == playRequest else { return }
            kodikResume = position
            kodikPosition = position ?? 0
            mode = .kodik(url)
            SystemNowPlaying.shared.refresh()
            if kodikLength > 0 {
                Store.shared.record(anime: anime, episode: episode, position: kodikPosition, duration: kodikLength,
                                    force: true, history: !isRewatch)
            }
            return
        }

        // A downloaded episode keeps the quality it was saved in.
        let q = kodikHere.map { Translation.Quality(href: "", quality: $0) }
            ?? kodikStream.map { Translation.Quality(href: $0.url.absoluteString, quality: $0.quality) }
            ?? wanted.flatMap { w in t.qualities.first { $0.quality == w } }
            ?? saved.flatMap { d in t.qualities.first { $0.quality == d.quality } }
            ?? t.pick(Prefs.streamQuality)
        if kodikHere != nil { Task { await otherKodikQualities(t) } }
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
            // Only got ready ahead, it isn't opened: it would go a day later.
            if autoplay { SmartCache.shared.markPlayed(episode.id) }
            log("Серия \(episode.number) уже на телефоне (умное воспроизведение), играю из кэша")
            let found = [cached] + (SiteSync.shared.online && !t.isKodik ? await API.shared.videoURLs(t, q) : [])
            guard token == loadToken, request == playRequest else { return }
            candidates = found
        } else {
            offlineItem = nil
            let found = await quickest(await API.shared.videoURLs(t, q))
            guard token == loadToken, request == playRequest else { return }
            candidates = found
            log("Адрес видео готов через \(VideoWarmup.ms(since: openedAt)) мс")
        }
        var start = position
        if start == nil, let fresh = await Self.freshStart(anime: anime, episode: episode, translation: t, kodiks: kodikTranslations) {
            guard token == loadToken, request == playRequest else { return }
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

    /// A saved Kodik episode offers the other qualities too, with internet.
    private func otherKodikQualities(_ t: Translation) async {
        guard let page = t.src.flatMap({ URL.lib($0) }), let links = await Self.kodikLinks(page, false),
              !links.isEmpty, current == t, mode == .native else { return }
        kodikQualities = Set(links.keys).union(kodikQualities).sorted(by: >)
    }

    /// The subtitles button over the video; remembered for the next episodes.
    func toggleSubtitles() {
        subtitlesOn.toggle()
        UserDefaults.standard.set(subtitlesOn, forKey: Prefs.Key.subtitles)
        log("Субтитры: \(subtitlesOn ? "включены" : "выключены")")
        setSubtitle(subtitlesOn && !cues.isEmpty ? SubtitleParser.text(at: playerTime, in: cues) : nil)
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
}
