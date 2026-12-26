import AVFoundation

/// The skip marks of an episode on the phone («Скачанное» or the cache of
/// «Умное воспроизведение»), found before it is opened: they are kept with
/// the file, so it starts with them, also without internet.
@MainActor
enum SkipsAhead {
    /// The bases' marks of this dub now, while there is internet, and what
    /// they lack from the file's own sound. `complete` false: something
    /// couldn't be read, to be looked for again later.
    static func find(anime: Anime, episode: Episode, translation t: Translation, episodes: [Episode],
                     file: URL) async -> (marks: [SkipSegment], complete: Bool) {
        await inTurn { await look(anime: anime, episode: episode, translation: t, episodes: episodes, file: file) }
    }

    private static func look(anime: Anime, episode: Episode, translation t: Translation, episodes: [Episode],
                             file: URL) async -> (marks: [SkipSegment], complete: Bool) {
        let duration = (try? await AVURLAsset(url: file).load(.duration).seconds) ?? 0
        let info = SiteSync.shared.online
            ? try? await SitePriority.background({ try await API.shared.episode(episode.id) }) : nil
        let bases = info == nil ? [] : await OpenSkips.shared.segments(
            anime: anime, episode: episode, target: t,
            kodikCandidates: info?.translations.filter(\.isKodik) ?? [], duration: duration)
        let site = PlayerModel.siteSkips(t)
        var marks = PlayerModel.ownFirst(site, PlayerModel.ownMarks(bases))
        var complete = info != nil
        if !isWhole(marks), Prefs.detectSkips, episodes.count > 1 {
            let heard = await SkipDetector.shared.segments(slug: anime.slug, anime: anime, episodes: episodes,
                                                           episode: episode, translation: t, durationHint: duration)
            if await SkipDetector.shared.cached(episode: episode.id, translation: t) == nil { complete = false }
            if let heard {
                let ours = PlayerModel.ownFirst(marks, heard)
                // Another release's marks, only where ours say it is cut the same.
                marks = PlayerModel.combine(PlayerModel.withChecked(ours, PlayerModel.verified(bases, by: ours, length: duration)))
            }
        }
        return (PlayerModel.single(marks), complete)
    }

    private static var last: Task<Void, Never>?

    /// Episodes ahead go one after another: several at once shared the
    /// connection, and read the same neighbours' sound again and again.
    static func inTurn<T>(_ work: @escaping @MainActor () async -> T) async -> T {
        let before = last
        let mine = Task { @MainActor in
            await before?.value
            return await work()
        }
        last = Task { _ = await mine.value }
        return await mine.value
    }

    /// The neighbours an episode is compared with are on their way to the
    /// phone: their sound is then read from the files, not asked of the server.
    static func waits(_ episode: Int, in episodes: [Episode], coming: Set<Int>) -> Bool {
        guard !coming.isEmpty, let i = episodes.firstIndex(where: { $0.id == episode }) else { return false }
        return [i - 1, i + 1].contains { episodes.indices.contains($0) && coming.contains(episodes[$0].id) }
    }

    /// Kept with the episode's file in this dub; nil: not looked for yet.
    static func saved(_ episode: Int, _ t: Translation) -> [SkipSegment]? {
        guard let list = DownloadManager.shared.skips(episode, t) ?? SmartCache.shared.skips(episode, t) else { return nil }
        // Turned off, what the sound gave isn't shown.
        return PlayerModel.single(PlayerModel.ownMarks(list)).filter { Prefs.detectSkips || $0.source != "звук" }
    }

    /// The kept marks of this episode are to be looked for again.
    static func savedStale(_ episode: Int, _ t: Translation) -> Bool {
        if DownloadManager.shared.skips(episode, t) != nil { return DownloadManager.shared.skipsStale(episode) }
        if SmartCache.shared.skips(episode, t) != nil { return SmartCache.shared.skipsStale(episode) }
        return false
    }

    /// Kept marks to look for again while there is internet: found by an
    /// older search, while something couldn't be read (no internet), or
    /// without the start or the end (then once a day: the bases may have
    /// them by now).
    static func stale(_ list: [SkipSegment]?, by: Int?, full: Bool?, at: Date?, now: Date = Date()) -> Bool {
        guard let list else { return true }
        if by != SkipDetector.algorithm || full != true { return true }
        if isWhole(list) { return false }
        return at.map { now.timeIntervalSince($0) > 24 * 3600 } ?? true
    }

    /// What the bases marked; what the sound found (alone or checking a base) goes.
    static func withoutOldSound(_ list: [SkipSegment]) -> [SkipSegment] {
        list.filter { !($0.source ?? "звук").hasPrefix("звук") }
    }

    /// Both the start and the end are marked: nothing more to look for.
    static func isWhole(_ list: [SkipSegment]) -> Bool {
        list.contains(where: \.atStart) && list.contains { !$0.atStart }
    }
}
