import AVFoundation
import AVKit
import Foundation

/// Opening an episode, the next and the previous one.
extension PlayerModel {
    // MARK: Episodes

    func load(_ ep: Episode, resume: Bool, waitFor site: Task<Void, Never>? = nil) async {
        openedAt = Date()
        record(force: true)
        Store.shared.persist()
        episode = ep
        DownloadManager.shared.removeWatched()
        notBegunAt = nil
        manualWatched = nil
        unmarkedAtEnd = false
        rewatching = nil
        followed = false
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
        cutOff = false
        openPaused = false
        held = false
        notice = nil
        if inPictureInPicture {
            // Picture in picture closes when its video is taken away: the
            // last frame stays until the next episode takes its place.
            player.pause()
            log("Картинка в картинке: серия \(ep.number) откроется в том же окне")
        } else {
            player.replaceCurrentItem(with: nil)
        }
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
            let r = try await askEpisode(ep)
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
            translations = TranslationPicker.sorted(r.translations, slug: anime.slug)
            let names = Set(r.translations.map(\.player)).sorted().joined(separator: ", ")
            log("Серия \(ep.number): вариантов \(r.translations.count) (\(names)), AnimeLib \(nativeTranslations.count), Kodik \(kodikTranslations.count)")
            guard let t = TranslationPicker.choose(translations, slug: anime.slug) else {
                mode = .message(Auth.shared.isLoggedIn
                    ? "Для этой серии нет видео."
                    : "Для плеера AnimeLib нужен вход.")
                return
            }
            await play(t, at: resumeSpot(ep, resume: resume))
        } catch {
            guard token == loadToken else { return }
            log("Серия \(ep.number) не открылась: \(error.localizedDescription)")
            // Cut off by iOS or without internet: opened again on return.
            cutOff = Self.isCancelled(error) || Self.isOffline(error)
            if Self.isCancelled(error), Self.isAway { return }
            mode = .message(Self.isOffline(error)
                ? "Нет интернета. Доступны только скачанные серии."
                : error.localizedDescription)
        }
    }

    /// A request iOS cut off is simply asked again.
    private func askEpisode(_ ep: Episode) async throws -> (animeId: Int?, translations: [Translation]) {
        do {
            return try await API.shared.episode(ep.id)
        } catch where Self.isCancelled(error) && !Task.isCancelled && !Self.isAway {
            log("Серия \(ep.number): запрос оборвался, повторяю")
            return try await API.shared.episode(ep.id)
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
        translations = TranslationPicker.sorted(list, slug: anime.slug)
        if let same = translations.first(where: { $0.id == current?.id }) { current = same }
        if animeId == nil { animeId = r.animeId }
    }

    func goNext() async {
        if let next { await load(next, resume: true) }
    }

    func goPrevious() async {
        if let previous { await load(previous, resume: true) }
    }
}
