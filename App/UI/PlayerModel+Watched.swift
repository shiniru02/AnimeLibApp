import AVFoundation
import AVKit
import Foundation

/// The watched mark, Kodik's messages and the end of an episode.
extension PlayerModel {
    // MARK: Watched

    var isWatched: Bool {
        manualWatched ?? SiteSync.shared.isWatched(episode, slug: anime.slug, episodes: episodes)
    }

    /// The «Просмотрено» button, here and on the site.
    func toggleWatched() {
        let watched = !isWatched
        let pos: Double
        let dur: Double
        pos = currentTime
        dur = duration
        let length = dur > 0 ? dur : (Store.shared.progress[episode.id]?.duration ?? 0)
        // The site keeps one spot per title: an episode well behind it is
        // marked in the app only. Taking the mark off the last one watched
        // still puts the site back on it.
        let point = SiteSync.shared.resumePoint(slug: anime.slug, episodes: episodes)?.episode
        let at = index ?? 0
        let pointAt = point.flatMap { p in episodes.firstIndex { $0.id == p.id } }
        // Taking the mark off takes it off every episode after this one too:
        // the site goes back to this one.
        // An episode the site isn't up to yet stays unwatched there anyway:
        // going to it would mark the ones before it.
        let siteAt = SiteSync.shared.bookmarks[anime.slug].flatMap { b in episodes.firstIndex { $0.id == b.episodeId } }
        let history = watched ? at >= (pointAt ?? 0) : at <= (pointAt ?? at)
        let moveSite = watched ? history : at <= (siteAt ?? at)
        let finishedNow = WatchRule.isFinished(position: pos, duration: length, endingStart: endingStart)
        manualWatched = watched
        unmarkedAtEnd = !watched && finishedNow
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
            let line = SiteSync.shared.watchedLine(slug: anime.slug, episodes: episodes)
            let n = Store.shared.unmark(later.filter {
                Store.shared.progress[$0.id] != nil || SiteSync.shared.isWatched($0, line: line)
            }.map(\.id))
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
                Store.shared.record(anime: anime, episode: episode, position: finishedNow ? 0 : pos,
                                    duration: length, force: true, history: history, seen: false)
            } else {
                // Not loaded yet, its length isn't known: the mark goes all the same.
                Store.shared.unmark([episode.id])
            }
        }
        let sitePosition: Double = watched ? length : (at == 0 || finishedNow ? 0 : pos)
        SiteSync.shared.setWatched(watched, anime: anime, episode: episode, next: next,
                                   position: sitePosition, duration: length, translation: current,
                                   moveSite: moveSite)
    }

    func setSubtitle(_ text: String?) {
        subtitleText = text
    }

    // MARK: Notices

    func clearNotice() { notice = nil }

    func didEnd(_ item: AVPlayerItem?) {
        guard let item, item === player.currentItem else { return }
        if !unmarkedAtEnd { saveSpot(duration, duration, force: true, save: true, ending: nil) }
        if Prefs.autoNext, let next {
            Task { await load(next, resume: false) }
        }
    }
}
