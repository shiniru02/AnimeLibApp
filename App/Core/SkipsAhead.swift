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
        return (marks, complete)
    }

    /// Kept with the episode's file in this dub; nil: not looked for yet.
    static func saved(_ episode: Int, _ t: Translation) -> [SkipSegment]? {
        guard let list = DownloadManager.shared.skips(episode, t) ?? SmartCache.shared.skips(episode, t) else { return nil }
        // Turned off, what the sound gave isn't shown.
        return PlayerModel.ownMarks(list).filter { Prefs.detectSkips || $0.source != "звук" }
    }

    /// Both the start and the end are marked: nothing more to look for.
    static func isWhole(_ list: [SkipSegment]) -> Bool {
        list.contains(where: \.atStart) && list.contains { !$0.atStart }
    }
}
