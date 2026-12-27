import Foundation
import Observation

/// Last watched episode of a title, for History and "Продолжить".
struct HistoryEntry: Codable, Identifiable, Hashable {
    var slug: String
    var title: String
    var cover: String?
    var episodeId: Int
    var episodeLabel: String
    var position: Double
    var duration: Double
    var updated: Date
    /// The device it was watched on; nil: this one, before 2.45.
    var device: String? = nil
    var id: String { slug }

    var fraction: Double { duration > 0 ? min(position / duration, 1) : 0 }
    var anime: Anime { Anime(slug: slug, title: title, cover: URL.lib(cover)) }
}

struct EpisodeProgress: Codable, Hashable {
    var position: Double
    var duration: Double
    /// Where the ending starts, when the player knew it (the site, AniSkip,
    /// AniLibria): from there the episode counts as watched, here and in
    /// the lists, as in the player.
    var endingStart: Double? = nil
    /// Seen to the end once: it stays watched while it is watched again.
    /// false: the mark was taken off by hand.
    var seen: Bool? = nil
    /// When the mark was last set or taken off (seconds since 1970), for the
    /// other devices; nil: before 2.49.
    var markedAt: Double? = nil
    var fraction: Double { duration > 0 ? min(position / duration, 1) : 0 }
    var finished: Bool { WatchRule.isFinished(position: position, duration: duration, endingStart: endingStart) }
    var watched: Bool { seen == true || finished }
    /// Unmarked by hand and not seen to the end since.
    var unmarked: Bool { seen == false && !finished }
    /// true: watched, false: taken off by hand, nil: neither.
    var mark: Bool? { watched ? true : (unmarked ? false : nil) }
}

/// When an episode counts as watched: once only the ending is left.
enum WatchRule {
    /// The ending's start from the site when it is known, otherwise the
    /// last 90 seconds of a normal episode (less for short ones).
    static func isFinished(position: Double, duration: Double, endingStart: Double? = nil) -> Bool {
        guard duration > 0, position > 0 else { return false }
        // Half a minute before the ending is enough; what comes after the
        // ending (a scene after the credits) is not needed.
        if let e = endingStart, e > duration * 0.5, e < duration { return position >= e - 30 }
        let tail = max(20, min(90, duration * 0.08))
        return duration - position <= tail
    }
}

/// Which team/translation type was picked for a title last time.
struct TeamChoice: Codable, Hashable {
    var teamId: Int?
    var typeId: Int?
    var player: String
}

@MainActor
@Observable
final class Store {
    static let shared = Store()

    private(set) var history: [HistoryEntry] = []
    private(set) var progress: [Int: EpisodeProgress] = [:]
    private(set) var teams: [String: TeamChoice] = [:]
    /// Dubs the user picked, most recent first; only for the order of the list.
    private(set) var favoriteTeams: [Int] = []
    /// The dub starred in each title's dub list, by slug. A title without a
    /// star has no favourite dub: nothing else stands in for it.
    private(set) var favorites: [String: Int] = [:]
    /// Dub names by team id, as the episodes gave them.
    private(set) var teamNames: [Int: String] = [:]

    /// Titles taken out of the history and when, for the other devices.
    @ObservationIgnored private var removed: [String: Date] = [:]
    /// Titles taken out of «Продолжить просмотр» and when; the history and
    /// the lists keep them.
    private(set) var hidden: [String: Date] = [:]
    /// Grows with every change of a title's spot made here.
    @ObservationIgnored private(set) var spotsRevision = 0
    /// Grows when marks from another device changed something here.
    private(set) var marksTaken = 0
    /// Everything was cleared then: older marks of other devices stay out.
    @ObservationIgnored private var marksCleared = 0.0

    private let defaults = UserDefaults.standard

    private init() {
        removed = load("removedTitles") ?? [:]
        hidden = load("hiddenFromContinue") ?? [:]
        marksCleared = load("marksCleared") ?? 0
        history = load("history") ?? []
        progress = load("progress") ?? [:]
        teams = load("teams") ?? [:]
        favoriteTeams = load("favoriteTeams") ?? []
        teamNames = load("teamNames") ?? [:]
        favorites = load("favoriteDubs") ?? [:]
        if favorites.isEmpty, defaults.object(forKey: "favoriteDubs") == nil,
           let kept = Keychain.value(for: "favoriteDubs"),
           let stars = try? JSONDecoder().decode([String: KeptDub].self, from: kept), !stars.isEmpty {
            // Reinstalled: the settings went, the keychain kept the stars.
            takeStars(stars)
            log("Любимые озвучки восстановлены после переустановки: \(stars.count)")
        }
        // The one star for every title (before 2.56) is not spread over them.
        if defaults.object(forKey: "favoriteTeam") != nil || Keychain.value(for: "favoriteDub") != nil {
            defaults.removeObject(forKey: "favoriteTeam")
            Keychain.setValue(nil, for: "favoriteDub")
            log("Общая любимая озвучка убрана: теперь звёздочка своя у каждого тайтла")
        }
        #if DEBUG
        takeTestStar()
        // The tests' episode starts anew in each of them: watched on through
        // a long run, it came to its end and the next one was opened.
        if ProcessInfo.processInfo.arguments.contains("-UITestFromStart") { progress[140687] = nil }
        #endif
    }

    #if DEBUG
    /// UI tests: a title's star for this launch only, as
    /// «-UITestStar 23695--tokyo-revengers-zoku-hen-anime:32416:AniDUB».
    func takeTestStar() {
        guard let s = defaults.string(forKey: "UITestStar") else { return }
        let parts = s.split(separator: ":").map(String.init)
        guard parts.count > 1, let id = Int(parts[1]) else { return }
        favorites = [parts[0]: id]  // only this star, whatever was kept
        if parts.count > 2 { teamNames[id] = parts[2] }
    }

    func forget(_ slug: String, _ all: [Episode]) {
        history.removeAll { $0.slug == slug }
        all.forEach { progress[$0.id] = nil }
    }

    /// What the unit tests may change; put back when they end, so their
    /// titles don't stay in «Продолжить просмотр» and the history.
    struct TestSnapshot {
        fileprivate let history: [HistoryEntry], progress: [Int: EpisodeProgress], teams: [String: TeamChoice]
        fileprivate let favoriteTeams: [Int], favorites: [String: Int], teamNames: [Int: String]
        fileprivate let removed: [String: Date], hidden: [String: Date], marksCleared: Double
    }

    func snapshotForTests() -> TestSnapshot {
        TestSnapshot(history: history, progress: progress, teams: teams, favoriteTeams: favoriteTeams,
                     favorites: favorites, teamNames: teamNames, removed: removed, hidden: hidden,
                     marksCleared: marksCleared)
    }

    /// Written at once, not handed to the other devices.
    func putBackForTests(_ s: TestSnapshot) {
        history = s.history; progress = s.progress; teams = s.teams
        favoriteTeams = s.favoriteTeams; favorites = s.favorites; teamNames = s.teamNames
        removed = s.removed; hidden = s.hidden; marksCleared = s.marksCleared
        save(history, "history"); save(progress, "progress"); save(teams, "teams")
        save(favoriteTeams, "favoriteTeams"); save(favorites, "favoriteDubs"); save(teamNames, "teamNames")
        save(removed, "removedTitles"); save(hidden, "hiddenFromContinue"); save(marksCleared, "marksCleared")
        saving.sync {}
    }

    func stand(_ anime: Anime, on episode: Episode, of all: [Episode]) {
        all.forEach { progress[$0.id] = nil }
        history.removeAll { $0.slug == anime.slug }
        history.insert(HistoryEntry(slug: anime.slug, title: anime.title, cover: anime.cover?.absoluteString, episodeId: episode.id,
                                    episodeLabel: episode.title, position: 300, duration: 1430, updated: Date()), at: 0)
    }
    #endif

    struct KeptDub: Codable, Equatable { var id: Int; var name: String? }

    /// The titles' stars with the dubs' names, for a backup.
    var starredDubs: [String: KeptDub] { favorites.mapValues { KeptDub(id: $0, name: teamNames[$0]) } }

    /// The stars from a backup: they stand as they were then.
    func restoreFavorites(_ stars: [String: KeptDub]) {
        favorites = [:]
        takeStars(stars)
        SyncItems.shared.changed(.dubs)
    }

    private func takeStars(_ stars: [String: KeptDub]) {
        for (slug, d) in stars {
            favorites[slug] = d.id
            if let n = d.name, !n.isEmpty { teamNames[d.id] = n }
        }
        save(teamNames, "teamNames")
        keepFavorites()
    }

    /// The stars, also in the keychain, so a reinstall keeps them.
    private func keepFavorites() {
        save(favorites, "favoriteDubs")
        Keychain.setValue(favorites.isEmpty ? nil : try? JSONEncoder().encode(starredDubs), for: "favoriteDubs")
    }

    /// The favourite dub of this title: the one starred in its dub list.
    func favorite(for slug: String) -> Int? { favorites[slug] }

    /// The star in a title's dub list: on for this dub, or off again. Only
    /// this title is changed.
    func toggleFavorite(_ t: Translation, slug: String) {
        guard let id = t.teamId else { return }
        favorites[slug] = favorites[slug] == id ? nil : id
        if !t.team.isEmpty { teamNames[id] = t.team; save(teamNames, "teamNames") }
        keepFavorites()
        log("Любимая озвучка «\(slug)»: \(favorites[slug] == nil ? "нет" : t.team)")
        SyncItems.shared.changed(.dubs)
    }

    // MARK: Dubs for the other devices

    /// The star, the dubs picked lately and the one picked for each title.
    func dubItems() -> [String: String] {
        var out: [String: String] = [:]
        for (slug, id) in favorites { out["star:" + slug] = SyncItems.json(KeptDub(id: id, name: teamNames[id])) }
        if !favoriteTeams.isEmpty { out["recent"] = SyncItems.json(favoriteTeams.map { KeptDub(id: $0, name: teamNames[$0]) }) }
        for (slug, t) in teams { out["team:" + slug] = SyncItems.json(t) }
        return out
    }

    /// Dubs picked or starred later on another device.
    func takeDubs(_ items: [String: String?]) {
        func name(_ d: KeptDub) { if let n = d.name, !n.isEmpty { teamNames[d.id] = n } }
        for (key, v) in items {
            if key.hasPrefix("star:") {
                // A title's star; the one star for every title (before 2.56) is left out.
                let star: KeptDub? = SyncItems.value(v)
                favorites[String(key.dropFirst(5))] = star?.id
                if let star { name(star) }
                keepFavorites()
            } else if key == "recent" {
                let list: [KeptDub] = SyncItems.value(v) ?? []
                list.forEach(name)
                favoriteTeams = list.map(\.id)
                save(favoriteTeams, "favoriteTeams")
            } else if key.hasPrefix("team:") {
                teams[String(key.dropFirst(5))] = SyncItems.value(v)
            }
        }
        save(teams, "teams")
        save(teamNames, "teamNames")
    }

    /// Keeps the names of the dubs met, for the favourite dub setting.
    func rememberTeams(_ list: [Translation]) {
        var changed = false
        for t in list {
            guard let id = t.teamId, !t.team.isEmpty, teamNames[id] != t.team else { continue }
            teamNames[id] = t.team
            changed = true
        }
        if changed { save(teamNames, "teamNames") }
    }

    /// `force` also writes to disk, so the spot survives the app being closed.
    /// `history: false` keeps the title's last spot where it was (an
    /// episode watched again, behind the one the title is up to).
    /// `seen` overrides the mark: false when it is taken off by hand.
    func record(anime: Anime, episode: Episode, position: Double, duration: Double, force: Bool = false,
                endingStart: Double? = nil, history moveHistory: Bool = true, seen: Bool? = nil) {
        guard duration > 0 else { return }
        defer { if force { persist(now: true) } }
        let old = progress[episode.id]
        let ending = endingStart ?? old?.endingStart
        var p = EpisodeProgress(position: position, duration: duration, endingStart: ending)
        p.seen = seen ?? (p.finished || old?.watched == true ? true : old?.seen)
        p.markedAt = old?.markedAt
        // Marked, unmarked, or seen to the end again: the other devices hear
        // of it, also when the title's spot stays where it is.
        if p.mark != nil, seen != nil || p.mark != old?.mark || (p.finished && old?.finished != true) {
            p.markedAt = Date().timeIntervalSince1970
            spotsRevision += 1
        }
        progress[episode.id] = p
        if p.watched, old?.watched != true { DownloadManager.shared.watched(episode.id) }
        guard moveHistory else { return }
        // Closed or paused where it already stood: nothing was watched, so
        // the spot doesn't become fresher than another device's.
        if let last = lastEntry(anime.slug), last.episodeId == episode.id,
           abs(last.position - position) < 0.5, old?.seen == p.seen { return }
        let entry = HistoryEntry(slug: anime.slug, title: anime.title, cover: anime.cover?.absoluteString,
                                 episodeId: episode.id, episodeLabel: episode.label,
                                 position: position, duration: duration, updated: Date(),
                                 device: ProgressSync.device)
        removed[anime.slug] = nil
        spotsRevision += 1
        history.removeAll { $0.slug == anime.slug }
        history.insert(entry, at: 0)
        if history.count > 300 { history.removeLast(history.count - 300) }
        if progress.count > 5000 { progress = progress.filter { !$0.value.watched } }
    }

    /// The mark taken off these episodes, back to the start; returns how
    /// many had one here. One watched by the site's spot only gets a record
    /// too, so that the other devices take its mark off as well.
    @discardableResult
    func unmark(_ ids: [Int]) -> Int {
        var n = 0
        let now = Date().timeIntervalSince1970
        for id in ids {
            var p = progress[id] ?? EpisodeProgress(position: 0, duration: 0)
            if p.watched || p.position > 0 { n += 1 }
            p.position = 0
            p.seen = false
            p.markedAt = now
            progress[id] = p
        }
        if !ids.isEmpty {
            spotsRevision += 1
            persist(now: true)
        }
        return n
    }

    /// The ending's start of an episode stopped at earlier, found since.
    func learnEnding(_ id: Int, from: Double) {
        // Unmarked by hand: it stays so until it is watched on.
        guard var p = progress[id], p.endingStart != from, p.seen != false else { return }
        let was = p.mark
        p.endingStart = from
        if p.finished, p.seen != true {
            p.seen = true
            if was != true { p.markedAt = Date().timeIntervalSince1970 }
        }
        progress[id] = p
        spotsRevision += 1
        persist()
    }

    /// Endings kept by "episode-dub" that can't be trusted any more.
    func forgetEndings(_ kept: [String: Double]) {
        var n = 0
        for (key, from) in kept {
            guard let id = key.split(separator: "-").first.flatMap({ Int($0) }),
                  var p = progress[id], p.seen != true, p.endingStart == from else { continue }
            p.endingStart = nil
            progress[id] = p
            n += 1
        }
        if n > 0 { persist() }
        log("Эндинги чужих озвучек забыты: \(n) из \(kept.count)")
    }

    /// Writes to disk; called on pause, episode change and when the player closes.
    /// `now`: done by the user, so the other devices hear of it at once.
    func persist(now: Bool = false) {
        save(history, "history")
        save(progress, "progress")
        save(teams, "teams")
        save(removed, "removedTitles")
        ProgressSync.shared.push(now: now)
    }

    // MARK: Other devices

    /// What the other devices need to know: every title's spot and the
    /// titles taken out lately.
    func spots() -> [TitleSpot] {
        let since = Date().addingTimeInterval(-90 * 86_400)
        return history.map { e in
            let p = progress[e.episodeId]
            return TitleSpot(slug: e.slug, title: e.title, cover: e.cover, episodeId: e.episodeId,
                             episodeLabel: e.episodeLabel, position: e.position, duration: e.duration,
                             endingStart: p?.endingStart, seen: p?.seen, updated: e.updated, device: e.device,
                             hidden: hidden[e.slug])
        } + removed.filter { $0.value > since }.map { TitleSpot(slug: $0.key, updated: $0.value, removed: true) }
    }

    /// Every episode's mark, for the other devices.
    func marks() -> EpisodeMarks {
        var all = EpisodeMarks()
        for (id, p) in progress {
            guard let mark = p.mark else { continue }
            let at = ((p.markedAt ?? 0) * 1000).rounded() / 1000
            if mark { all.watched[id] = at } else { all.unwatched[id] = at }
        }
        return all
    }

    /// Takes in marks set or taken off later on other devices. Returns how
    /// many episodes changed here.
    @discardableResult
    func takeMarks(from files: [ProgressFile]) -> Int {
        var changed = 0, dated = false
        for (id, m) in SpotMerge.marks(in: files) {
            let old = progress[id]
            guard SpotMerge.wins(m, over: old?.mark, at: old?.markedAt, cleared: marksCleared) else { continue }
            var p = old ?? EpisodeProgress(position: 0, duration: 0)
            p.seen = m.watched
            p.markedAt = m.at
            // Left inside the ending it would still read as watched.
            if !m.watched, p.finished { p.position = 0 }
            if p.mark != old?.mark { changed += 1 }
            progress[id] = p
            dated = true
        }
        if dated { persist() }
        if changed > 0 { marksTaken += 1 }
        return changed
    }

    /// Takes in fresher spots from other devices. Returns the titles that
    /// changed, each with the episode it stood on here before.
    func take(_ fresh: [TitleSpot]) -> [String: Int?] {
        var before: [String: Int?] = [:]
        for s in fresh {
            let old = lastEntry(s.slug)?.episodeId
            history.removeAll { $0.slug == s.slug }
            if s.removed == true {
                removed[s.slug] = s.updated
                if old != nil { before[s.slug] = .some(old) }
                continue
            }
            removed[s.slug] = nil
            history.append(HistoryEntry(slug: s.slug, title: s.title, cover: s.cover, episodeId: s.episodeId,
                                        episodeLabel: s.episodeLabel, position: s.position, duration: s.duration,
                                        updated: s.updated, device: s.device))
            progress[s.episodeId] = EpisodeProgress(position: s.position, duration: s.duration,
                                                    endingStart: s.endingStart ?? progress[s.episodeId]?.endingStart,
                                                    seen: s.seen ?? progress[s.episodeId]?.seen,
                                                    markedAt: s.seen == nil ? progress[s.episodeId]?.markedAt
                                                        : s.updated.timeIntervalSince1970)
            before[s.slug] = .some(old)
        }
        guard !fresh.isEmpty else { return [:] }
        history.sort { $0.updated > $1.updated }
        for e in history.dropFirst(300) { before[e.slug] = nil }
        if history.count > 300 { history.removeLast(history.count - 300) }
        persist()
        return before
    }

    func lastEntry(_ slug: String) -> HistoryEntry? {
        history.first { $0.slug == slug }
    }

    func setTeam(_ t: Translation, for slug: String) {
        teams[slug] = TeamChoice(teamId: t.teamId, typeId: t.typeId, player: t.player)
        save(teams, "teams")
        if let id = t.teamId {
            if teamNames[id] != t.team, !t.team.isEmpty { teamNames[id] = t.team; save(teamNames, "teamNames") }
            favoriteTeams.removeAll { $0 == id }
            favoriteTeams.insert(id, at: 0)
            if favoriteTeams.count > 8 { favoriteTeams.removeLast(favoriteTeams.count - 8) }
            save(favoriteTeams, "favoriteTeams")
        }
        SyncItems.shared.changed(.dubs)
    }

    /// What «Продолжить просмотр» shows: not taken out since it was watched.
    func isShownToContinue(_ e: HistoryEntry) -> Bool { hidden[e.slug].map { e.updated > $0 } ?? true }

    /// «Убрать» in «Продолжить просмотр»: until the title is watched again.
    func hideFromContinue(_ slug: String) {
        hidden[slug] = Date()
        save(hidden, "hiddenFromContinue")
        spotsRevision += 1
        persist(now: true)
    }

    /// Titles taken out on the other devices.
    func takeHidden(from files: [ProgressFile]) {
        let all = SpotMerge.hidden(hidden, in: files)
        guard all != hidden else { return }
        hidden = all
        save(hidden, "hiddenFromContinue")
    }

    func removeHistory(_ slug: String) {
        history.removeAll { $0.slug == slug }
        removed[slug] = Date()
        spotsRevision += 1
        persist(now: true)
    }

    func clearHistory() {
        for e in history { removed[e.slug] = Date() }
        history = []
        progress = [:]
        marksCleared = Date().timeIntervalSince1970
        save(marksCleared, "marksCleared")
        spotsRevision += 1
        persist(now: true)
    }

    func restore(history: [HistoryEntry], progress: [Int: EpisodeProgress], teams: [String: TeamChoice], favoriteTeams: [Int]) {
        // It must hold on the other devices too, not be overwritten by them.
        let now = Date()
        let back = RestoreStamp.history(history, over: self.history, removed: removed, at: now, device: ProgressSync.device)
        for slug in back.gone { removed[slug] = now }
        self.history = back.history
        self.progress = RestoreStamp.progress(progress, over: self.progress, at: now.timeIntervalSince1970)
        self.teams = teams
        self.favoriteTeams = favoriteTeams
        for e in history { removed[e.slug] = nil }
        SyncItems.shared.changed(.dubs)
        spotsRevision += 1
        marksTaken += 1
        persist(now: true)
        save(favoriteTeams, "favoriteTeams")
    }

    private func load<T: Decodable>(_ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Written off the main thread, one after another in the order asked:
    /// the whole history and every episode's spot were encoded on it every
    /// 20 seconds of watching. Leaving the app waits for them (`finishSaving`).
    private let saving = DispatchQueue(label: "store-save", qos: .utility)

    private func save<T: Encodable>(_ value: T, _ key: String) {
        let defaults = defaults
        saving.async {
            if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
        }
    }

    /// Everything asked to be saved is in the settings once this returns.
    func finishSaving() {
        saving.sync {}
    }
}

/// Going back to a saved version: what it changes is dated now, so it wins
/// on the other devices as well. What it leaves as it was keeps its time.
enum RestoreStamp {
    static func history(_ saved: [HistoryEntry], over now: [HistoryEntry], removed: [String: Date], at: Date, device: String?)
        -> (history: [HistoryEntry], gone: [String]) {
        let current = Dictionary(now.map { ($0.slug, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [HistoryEntry] = [], moved = 0.0
        for var e in saved {
            if let c = current[e.slug] {
                if c.episodeId == e.episodeId, abs(c.position - e.position) < 0.5 { out.append(c); continue }
            } else if removed[e.slug] == nil { out.append(e); continue }
            // Kept in the order they had.
            e.updated = at.addingTimeInterval(-moved * 0.02)
            e.device = device
            moved += 1
            out.append(e)
        }
        let kept = Set(saved.map(\.slug))
        return (out.sorted { $0.updated > $1.updated }, now.map(\.slug).filter { !kept.contains($0) })
    }

    static func progress(_ saved: [Int: EpisodeProgress], over now: [Int: EpisodeProgress], at: Double) -> [Int: EpisodeProgress] {
        var out = saved
        for (id, c) in now {
            guard let mark = c.mark else { continue }
            var p = saved[id] ?? EpisodeProgress(position: 0, duration: 0)
            if p.mark == mark {
                p.markedAt = c.markedAt
            } else {
                if p.mark == nil { p.seen = false }
                // Never marked then and taken off since: the same thing.
                p.markedAt = p.mark == mark ? c.markedAt : at
            }
            out[id] = p
        }
        return out
    }
}

/// Picks the translation to start with: the one used last time for this title,
/// else the preferred type (voice-over/subtitles), AnimeLib player before Kodik, then by views.
enum TranslationPicker {
    /// AnimeLib player first, then the dubs picked before (this title's star
    /// on top), then the preferred kind (dub or subs), then the most watched.
    @MainActor
    static func sorted(_ list: [Translation], slug: String) -> [Translation] {
        let preferred = Prefs.translationType
        var favorites = Store.shared.favoriteTeams
        if let f = Store.shared.favorite(for: slug) { favorites.removeAll { $0 == f }; favorites.insert(f, at: 0) }
        func rank(_ t: Translation) -> Int {
            guard let id = t.teamId, let i = favorites.firstIndex(of: id) else { return 99 }
            return i
        }
        return list.filter(\.isSupported).sorted { a, b in
            let ka = (a.isNative ? 0 : 1, rank(a), preferred == 0 || a.typeId == preferred ? 0 : 1, -a.views)
            let kb = (b.isNative ? 0 : 1, rank(b), preferred == 0 || b.typeId == preferred ? 0 : 1, -b.views)
            return ka < kb
        }
    }

    @MainActor
    static func isFavorite(_ t: Translation, slug: String) -> Bool {
        t.teamId != nil && t.teamId == Store.shared.favorite(for: slug)
    }

    @MainActor
    static func choose(_ list: [Translation], slug: String) -> Translation? {
        let candidates = sorted(list, slug: slug)
        if let saved = Store.shared.teams[slug] {
            let sameTeam = candidates.filter { $0.teamId == saved.teamId && $0.teamId != nil }
            if let t = sameTeam.first(where: { $0.typeId == saved.typeId && $0.player == saved.player })
                ?? sameTeam.first(where: { $0.typeId == saved.typeId })
                ?? sameTeam.first {
                return t
            }
        }
        return candidates.first
    }
}
