import Foundation
import Network
import Observation

/// Where the account stopped in a title, as the site keeps it: the episode
/// and the second (the site's "Продолжить" uses the same record).
struct SiteBookmark: Hashable {
    let episodeId: Int?
    let position: Double
    let status: Int?
    let updated: Date?
    /// The dub it was watched in: the ending starts at its own time in each.
    var team: Int? = nil
    var kodik: Bool? = nil
    /// On the episode at 0:00. The eye on the site's episode list leaves it
    /// so (the site's player writes the time as it plays), but so did the
    /// app, putting the site on the next episode after one was watched.
    var atStart = false
}

extension SiteBookmark {
    /// nil: not in any list.
    init?(_ d: JSON) {
        guard d.isObject else { return nil }
        let position = Timecode.seconds(d["progress"].string)
        let player = d["meta"]["player"].string
        self.init(episodeId: d["item_id"].int,
                  position: position,
                  status: d["status"].int,
                  updated: d["updated_at"].string.flatMap(SiteSync.parseDate),
                  team: d["meta"]["team"].int,
                  kodik: player.map { $0 == "Kodik" },
                  atStart: d["item_id"].int != nil && position <= 0)
    }
}

/// "12:40" and "1:02:03" both ways, as the site writes them.
enum Timecode {
    static func seconds(_ s: String?) -> Double {
        guard let s else { return 0 }
        let parts = s.split(separator: ":").map { Double($0) ?? 0 }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    static func site(_ t: Double) -> String {
        let s = max(0, Int(t.isFinite ? t : 0))
        let h = s / 3600, m = s / 60 % 60, sec = s % 60
        return h > 0 ? String(format: "%02d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    /// For people: 12:40, 1:02:03.
    static func display(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension API {
    /// GET /anime/{slug}/bookmark. nil when the title isn't in any list.
    func siteBookmark(_ slug: String) async throws -> SiteBookmark? {
        do {
            return SiteBookmark(try await call("/anime/\(slug)/bookmark").data)
        } catch let e as APIError where e.status == 404 {
            return nil
        }
    }

    /// The site answered and refused the spot. No connection, a sign-in that
    /// ran out or a busy site say nothing about a missing bookmark.
    static func mayLackBookmark(_ error: Error) -> Bool {
        guard let e = error as? APIError else { return false }
        return ![0, 401, 403, 408, 429].contains(e.status)
    }

    /// POST /bookmarks, the same request the site's player sends while you watch.
    func saveSiteProgress(slug: String, episode: Episode, seconds: Double, status: Int,
                          translation: Translation?) async throws {
        var meta: [String: Any] = ["item_number": episode.number]
        if let t = translation {
            if let team = t.teamId { meta["team"] = team }
            if let type = t.typeId { meta["translation_type"] = type }
            meta["player"] = t.player
        }
        let body: [String: Any] = [
            "media_type": "anime",
            "media_slug": slug,
            "bookmark": ["item_id": episode.id, "status": status, "progress": Timecode.site(seconds)],
            "meta": meta,
        ]
        do {
            _ = try await call("/bookmarks", method: "POST", body: body)
        } catch where Self.mayLackBookmark(error) {
            // A title with no bookmark yet: create it in the list first, then save again.
            log("Прогресс на сайт: \(errorText(error)), создаю закладку")
            _ = try await call("/bookmarks", method: "POST", body: [
                "media_type": "anime", "media_slug": slug, "bookmark": ["status": status], "meta": [String: Any](),
            ])
            _ = try await call("/bookmarks", method: "POST", body: body)
        }
    }
}

/// Keeps "where I stopped" the same in the app and on the site.
@MainActor
@Observable
final class SiteSync {
    static let shared = SiteSync()

    /// The site's "Смотрю" list; a title with no list goes there, as on the site.
    static let watchingFolder = 21

    private(set) var bookmarks: [String: SiteBookmark] = [:]
    /// Goes up each time a title has come into a list, moved or left one: the
    /// library counts again.
    private(set) var listChanges = 0
    /// Titles in no list as far as the app knows, on their way into one.
    @ObservationIgnored private var joining: Set<String> = []

    private func joined(_ slug: String) {
        if joining.remove(slug) != nil { listChanges += 1 }
    }
    /// Lengths and ending starts of episodes the site's spot is on, looked up
    /// when the phone has not played them: without them a spot at 23:43 of a
    /// watched episode reads as "stopped at 23:43".
    private var lengths: [Int: Double] = [:]
    /// By episode and dub. Those kept under "episodeEndings" before 2.57.10
    /// could be another dub's: they are left out.
    private(set) var endings: [String: Double] = (UserDefaults.standard.dictionary(forKey: endingsKey) as? [String: Double]) ?? [:]
    private static let endingsKey = "episodeOwnEndings"
    @ObservationIgnored private var lookups: [String: Task<Void, Never>] = [:]
    /// Episodes and dubs whose ending nobody has: not asked for again until
    /// the app is started anew.
    @ObservationIgnored private var noEnding: Set<String> = []

    private static func key(_ id: Int, _ team: Int?) -> String { "\(id)-\(team ?? 0)" }

    /// A spot that may be inside the ending without the app knowing: far in,
    /// but not yet in the last seconds that count as the end by themselves.
    static func mayBeEnding(_ position: Double, of duration: Double) -> Bool {
        duration > 0 && position > duration * 0.75 && !WatchRule.isFinished(position: position, duration: duration)
    }

    /// Looks up what is missing to tell a watched episode by where it was
    /// left: its length, and where the ending starts in the dub it was
    /// watched in. Neither the site nor Kodik's player say it with the spot.
    private func learn(_ id: Int, at position: Double, team: Int?, kodik: Bool?) {
        let key = Self.key(id, team)
        let length = knownLength(id)
        guard endings[key] == nil, !noEnding.contains(key), lookups[key] == nil,
              length.map({ Self.mayBeEnding(position, of: $0) }) ?? true else { return }
        lookups[key] = Task {
            defer { lookups[key] = nil }
            var d = length
            if d == nil {
                d = await EpisodeThumbnails.shared.length(for: id)
                if let d { lengths[id] = d }
            }
            // With no length either the ending alone has to do.
            if let d, !Self.mayBeEnding(position, of: d) { return }
            guard let all = try? await SitePriority.background({ try await API.shared.episode(id) }).translations else { return }
            let same = all.filter { team != nil && $0.teamId == team }
            let dub = same.first { $0.isKodik == kodik } ?? same.first
            var from = dub?.ending?.from
            if from == nil {
                from = await OpenSkips.shared.kodikEnding(episodeId: id, target: dub, candidates: all.filter(\.isKodik), duration: d ?? 0)
            }
            log("Серия \(id) остановлена на \(Timecode.display(position)): длина \(d.map { Timecode.display($0) } ?? "нет"), эндинг с \(from.map { Timecode.display($0) } ?? "нет") (\(dub?.team ?? "озвучка неизвестна"))")
            guard let from, from > 0 else { noEnding.insert(key); return }
            takeEndings([key: from])
            SyncItems.shared.changed(.skips)
        }
    }

    /// Found now, or on another device.
    func takeEndings(_ found: [String: Double]) {
        endings.merge(found) { $1 }
        UserDefaults.standard.set(endings, forKey: Self.endingsKey)
    }

    /// Once after the update: the endings that could be another dub's go from
    /// the episodes not watched yet. Marks already set stay.
    func dropForeignEndings() {
        let d = UserDefaults.standard, old = "episodeEndings"
        guard let kept = d.dictionary(forKey: old) as? [String: Double] else { return }
        Store.shared.forgetEndings(kept)
        d.removeObject(forKey: old)
    }

    /// The same for the app's own spot of a title, whichever device it is from.
    func learnEnding(slug: String, episodeId id: Int) {
        guard let p = Store.shared.progress[id], p.endingStart == nil, p.seen != false,
              Self.mayBeEnding(p.position, of: p.duration) else { return }
        // The site's record of the very same spot knows the dub for sure.
        let b = bookmarks[slug].flatMap { $0.episodeId == id && abs($0.position - p.position) < 5 ? $0 : nil }
        let saved = Store.shared.teams[slug]
        let team = b?.team ?? saved?.teamId
        learn(id, at: p.position, team: team, kodik: b?.kodik ?? saved.map { $0.player == "Kodik" })
        Task {
            await lookups[Self.key(id, team)]?.value
            if let from = endings[Self.key(id, team)] { Store.shared.learnEnding(id, from: from) }
        }
    }

    /// Waits until it is known whether the title's spot is an ending.
    func settled(_ slug: String) async {
        if let b = bookmarks[slug], let id = b.episodeId { await lookups[Self.key(id, b.team)]?.value }
    }

    /// Where the episode's ending starts, in the dub of the site's spot if it
    /// stands on this episode.
    private func knownEnding(_ id: Int) -> Double? {
        bookmarks.values.first { $0.episodeId == id }.flatMap { endings[Self.key(id, $0.team)] }
            ?? Store.shared.progress[id]?.endingStart
    }

    @ObservationIgnored private var lastPush: [String: (episode: Int, position: Double, at: Date)] = [:]

    var enabled: Bool { enabledInTests ?? (Auth.shared.isLoggedIn && Prefs.markViewed) }
    /// Tests send through their own `save`, whatever the account and the setting.
    @ObservationIgnored var enabledInTests: Bool?

    @ObservationIgnored private var fetchedAt: [String: Date] = [:]

    /// What the user's list on the site says of a title besides the spot:
    /// `stamp` changes when an episode comes out.
    struct Listed {
        var stamp: String?
        /// How many episodes there will be.
        var total: Int?
    }
    @ObservationIgnored private(set) var listed: [String: Listed] = [:]

    /// A page of the user's list: every title with its spot in one answer.
    func take(_ list: [JSON], askedAt: Date) {
        for j in list {
            let media = j["media"]
            guard let slug = media["slug_url"].string ?? media["slug"].string else { continue }
            let count = media["items_count"]
            let out = count["uploaded"].int ?? count.int
            listed[slug] = Listed(stamp: out.map { "\($0) \(media["last_item_at"].string ?? "")" },
                                  total: count["total"].int.flatMap { $0 > 0 ? $0 : nil })
            // Changed here since: the answer is from before it.
            guard newest[slug] == nil, let b = SiteBookmark(j),
                  bookmarks[slug]?.updated.map({ $0 <= askedAt }) ?? true else { continue }
            if bookmarks[slug] != b { bookmarks[slug] = b }
            fetchedAt[slug] = Date()
            learned(b, slug)
        }
    }

    private func learned(_ b: SiteBookmark?, _ slug: String) {
        if let b, let id = b.episodeId, b.position > 0 { learn(id, at: b.position, team: b.team, kodik: b.kodik) }
        if let e = Store.shared.lastEntry(slug) { learnEnding(slug: slug, episodeId: e.episodeId) }
    }

    /// The site's spot, read again only when the last read is older than a
    /// minute (the title page has usually just read it).
    /// Takes the title out of every list on the site, as the site's «Удалить
    /// из списка»: its bookmark goes.
    func removeFromLists(_ anime: Anime) async throws {
        let d = try await API.shared.call("/anime/\(anime.slug)/bookmark").data
        guard let id = d["id"].int else { bookmarks[anime.slug] = nil; return }
        _ = try await API.shared.call("/bookmarks/\(id)", query: [("media_type", "anime")], method: "DELETE",
                                      body: ["media_type": "anime"])
        bookmarks[anime.slug] = nil
        fetchedAt[anime.slug] = nil
        listChanges += 1
        log("Сайт: «\(anime.title)» убран из списков")
    }

    /// Moves the title to another list on the site; where you stopped stays.
    func moveToList(_ anime: Anime, status: Int) async throws {
        let slug = anime.slug
        let b = bookmarks[slug]
        var bookmark: [String: Any] = ["status": status]
        if let e = b?.episodeId {
            bookmark["item_id"] = e
            bookmark["progress"] = Timecode.site(b?.position ?? 0)
        }
        _ = try await API.shared.call("/bookmarks", method: "POST", body: [
            "media_type": "anime", "media_slug": slug, "bookmark": bookmark, "meta": [String: Any](),
        ])
        bookmarks[slug] = SiteBookmark(episodeId: b?.episodeId, position: b?.position ?? 0, status: status, updated: Date(),
                                       team: b?.team, kodik: b?.kodik)
        listChanges += 1
        log("Сайт: «\(anime.title)» перенесён в список \(status)")
    }

    #if DEBUG
    /// Tests: the site's spot as if it had just been read.
    func takeBookmarkForTests(_ slug: String, _ b: SiteBookmark?) { bookmarks[slug] = b }
    #endif

    func refreshIfStale(_ slug: String, within: Double = 60) async {
        if let at = fetchedAt[slug], Date().timeIntervalSince(at) < within { return }
        await refresh(slug)
    }

    @discardableResult
    func refresh(_ slug: String) async -> SiteBookmark? {
        guard Auth.shared.isLoggedIn else { return nil }
        // Not while a spot is on its way there: the answer would be the old one.
        await sending[slug]?.value
        do {
            let b = try await API.shared.siteBookmark(slug)
            bookmarks[slug] = b
            fetchedAt[slug] = Date()
            learned(b, slug)
            if let b {
                log("Сайт: \(slug) остановились на серии id \(b.episodeId.map { String($0) } ?? "?") с \(Timecode.display(b.position))"
                    + (isDone(b) && b.atStart ? " — отмечена просмотренной на сайте" : ""))
            }
            return b
        } catch {
            log("Закладка с сайта: \(errorText(error))")
            return bookmarks[slug]
        }
    }

    /// Where to start an episode: the site's spot when it is newer than the app's.
    func resume(slug: String, episode: Episode) -> (position: Double, fromSite: Bool)? {
        let local = Store.shared.progress[episode.id]
        let localEntry = Store.shared.lastEntry(slug)
        if let b = bookmarks[slug], b.episodeId == episode.id, b.position > 10,
           !isPlayedOut(episode.id, at: b.position) {
            let localIsNewer = localEntry?.episodeId == episode.id
                && (b.updated.map { localEntry!.updated > $0.addingTimeInterval(5) } ?? false)
            if !localIsNewer { return (position: b.position, fromSite: true) }
        }
        // Where it stopped, even inside the ending; only a played-out episode starts over.
        if let local, local.position > 10, local.duration - local.position > 5 {
            return (position: local.position, fromSite: false)
        }
        return nil
    }

    /// The episode to open from the title page, and where in it.
    func resumePoint(slug: String, episodes: [Episode]) -> (episode: Episode, position: Double, fromSite: Bool)? {
        let localEntry = Store.shared.lastEntry(slug)
        var fromLocal: (Episode, Double)?
        if let last = localEntry, let i = episodes.firstIndex(where: { $0.id == last.episodeId }) {
            let watched = Store.shared.progress[last.episodeId]?.watched ?? false
            if watched {
                fromLocal = (Self.following(i, in: episodes), 0)
            } else {
                fromLocal = (episodes[i], last.position)
            }
        }
        if let b = bookmarks[slug], let i = episodes.firstIndex(where: { $0.id == b.episodeId }) {
            let localIsNewer = localEntry.map { l in b.updated.map { l.updated > $0.addingTimeInterval(5) } ?? false } ?? false
            if !localIsNewer || fromLocal == nil {
                // The site keeps the last episode at its very end when there
                // is no next one yet: that one is watched, not to resume.
                if isDone(b) {
                    return (episode: Self.following(i, in: episodes), position: 0, fromSite: true)
                }
                return (episode: episodes[i], position: b.position, fromSite: true)
            }
        }
        if let fromLocal { return (episode: fromLocal.0, position: fromLocal.1, fromSite: false) }
        return nil
    }

    /// The episode to go on with after a watched one: the next not marked yet
    /// (the mark may come from another device), or the last one out.
    private static func following(_ i: Int, in episodes: [Episode]) -> Episode {
        episodes[(i + 1)...].first { Store.shared.progress[$0.id]?.watched != true } ?? episodes[episodes.count - 1]
    }

    /// The episode's length as far as the app knows it: from playing it, or
    /// from its frames (read when the list showed it).
    func knownLength(_ episodeId: Int) -> Double? {
        if let d = Store.shared.progress[episodeId]?.duration, d > 0 { return d }
        if let d = lengths[episodeId] { return d }
        let cached = UserDefaults.standard.dictionary(forKey: "episodeDurations") as? [String: Double]
        return cached?[String(episodeId)] ?? estimated[episodeId]
    }

    /// Lengths of episodes the site's spot is on, taken from the episodes
    /// next to them when their own is not known (its frame not made yet):
    /// an episode watched to the end on the site then counts as watched.
    @ObservationIgnored private var estimated: [Int: Double] = [:]

    /// The usual length of the episodes around this one, as far as known.
    nonisolated static func typicalLength(around i: Int, of lengths: [Double?]) -> Double? {
        let near = lengths.indices.filter { $0 != i && abs($0 - i) <= 6 }.compactMap { lengths[$0] }.filter { $0 > 0 }.sorted()
        return near.isEmpty ? nil : near[near.count / 2]
    }

    /// A spot at the end of the episode: only the ending or the last
    /// seconds were left.
    func isPlayedOut(_ episodeId: Int, at position: Double, length: Double? = nil) -> Bool {
        if Store.shared.progress[episodeId]?.watched == true, position <= 0 { return true }
        guard position > 0 else { return false }
        guard let d = length ?? knownLength(episodeId), d > 0 else {
            // No length yet: the ending's start from the site's timecodes will do.
            if let e = knownEnding(episodeId) { return position >= e - 30 }
            return false
        }
        return WatchRule.isFinished(position: position, duration: d, endingStart: knownEnding(episodeId))
    }

    /// The episode the site's spot is on is watched: marked so on the site,
    /// or left with only its ending to go.
    func isDone(_ b: SiteBookmark) -> Bool {
        guard let id = b.episodeId, Store.shared.progress[id]?.unmarked != true else { return false }
        return (b.atStart && !movedOnByApp(b)) || isPlayedOut(id, at: b.position)
    }

    /// The app never leaves the site at 0:00, which is the site's own mark:
    /// a spot at the start of an episode is written as 0:01.
    static let leastSpot: Double = 1

    /// Before 2.56.2 the spot at 0:00 could be the app's own: it put the site on the next episode
    /// when it marked one watched (here or on another device) about then.
    private func movedOnByApp(_ b: SiteBookmark) -> Bool {
        guard let at = b.updated?.timeIntervalSince1970 else { return false }
        return Self.markedAbout(at, in: Store.shared.progress, except: b.episodeId)
    }

    nonisolated static func markedAbout(_ at: Double, in progress: [Int: EpisodeProgress], except id: Int?) -> Bool {
        progress.contains { key, p in key != id && p.watched && p.markedAt.map { abs($0 - at) < 180 } ?? false }
    }

    /// Watched by the app's own record, or because the site has moved past it.
    func isWatched(_ ep: Episode, slug: String, episodes: [Episode]) -> Bool {
        isWatched(ep, line: watchedLine(slug: slug, episodes: episodes))
    }

    /// An episode behind the one the title is up to (the site's spot, or the
    /// app's last one): watching or marking it moves nothing back.
    func isBehind(_ ep: Episode, slug: String, episodes: [Episode]) -> Bool {
        guard let point = resumePoint(slug: slug, episodes: episodes)?.episode else { return false }
        return ep.itemNumber < point.itemNumber
    }

    /// Where the site's spot is in the list, looked up once for a whole
    /// list: looking it up for every episode made long series (1000+
    /// episodes) freeze the title page.
    func watchedLine(slug: String, episodes: [Episode]) -> Int? {
        guard let b = bookmarks[slug], let i = episodes.firstIndex(where: { $0.id == b.episodeId }) else { return nil }
        let id = episodes[i].id
        if b.position > 0, knownLength(id) == nil {
            let near = episodes[max(0, i - 6)...min(episodes.count - 1, i + 6)]
            let lo = near.startIndex
            if let d = Self.typicalLength(around: i - lo, of: near.map { knownLength($0.id) }) {
                estimated[id] = d
                log("Сайт: длина серии id \(id) неизвестна, беру по соседним — \(Timecode.display(d))")
            }
        }
        return episodes[i].itemNumber
    }

    func isWatched(_ ep: Episode, line: Int?) -> Bool {
        if Store.shared.progress[ep.id]?.watched == true { return true }
        if Store.shared.progress[ep.id]?.unmarked == true { return false }
        if line == ep.itemNumber, let b = bookmarks.values.first(where: { $0.episodeId == ep.id }),
           isDone(b) { return true }
        if let line { return ep.itemNumber < line }
        return false
    }

    /// Saves the spot on the site. A finished episode moves the site on to the next one.
    func push(anime: Anime, episode: Episode, next: Episode?, position: Double, duration: Double,
              translation: Translation?, force: Bool, endingStart: Double? = nil, now: Date = Date()) {
        guard duration > 0 else { return }
        let finished = WatchRule.isFinished(position: position, duration: duration,
                                            endingStart: endingStart ?? translation?.ending?.from)
        if finished {
            KikuSync.shared.scrobble(anime: anime, episode: episode, manual: false)
        }
        guard enabled else { return }
        let target = finished ? (next ?? episode) : episode
        let seconds = max(finished ? (next == nil ? position : 0) : position, Self.leastSpot)
        guard finished || position >= 5 else { return }

        let slug = anime.slug
        if let last = lastPush[slug] {
            if last.episode == target.id, abs(last.position - seconds) < 2 { return }
            if !force, last.episode == target.id, now.timeIntervalSince(last.at) < 60 { return }
        }
        lastPush[slug] = (target.id, seconds, now)
        if bookmarks[slug] == nil { joining.insert(slug) }
        let status = bookmarks[slug]?.status ?? Self.watchingFolder
        bookmarks[slug] = SiteBookmark(episodeId: target.id, position: seconds, status: status, updated: Date(),
                                       team: translation?.teamId, kodik: translation?.isKodik)
        send(.init(kind: .progress, slug: slug, episode: target, seconds: seconds,
                   status: status, translation: translation, at: Date()),
             done: !finished ? nil : next == nil
                ? "Сайт: последняя серия \(episode.number) просмотрена (\(Timecode.display(position)) из \(Timecode.display(duration)))"
                : "Сайт: серия \(episode.number) просмотрена на \(Timecode.display(position)) из \(Timecode.display(duration)), дальше \(target.title)")
    }

    /// The request itself; tests put their own here.
    @ObservationIgnored var save: (Pending) async throws -> Void = { p in
        guard let ep = p.episode else { return }
        try await API.shared.saveSiteProgress(slug: p.slug, episode: ep, seconds: p.seconds,
                                              status: p.status, translation: p.translation)
    }
    @ObservationIgnored private var sending: [String: Task<Void, Never>] = [:]
    /// The last spot given to send, per title, while any is on its way.
    @ObservationIgnored private var newest: [String: UUID] = [:]

    /// Sends a title's spot after the ones sent before it: side by side, the
    /// spot saved a moment earlier could arrive last and undo a mark taken off.
    private func send(_ p: Pending, done: String?) {
        let before = sending[p.slug]
        let waits = newest[p.slug] != nil
        let id = UUID()
        newest[p.slug] = id
        sending[p.slug] = Task {
            await before?.value
            // A later spot came while this one waited: only that one goes.
            guard !waits || newest[p.slug] == id else { return }
            defer { if newest[p.slug] == id { newest[p.slug] = nil } }
            do {
                try await save(p)
                joined(p.slug)
                // What was still waiting for this title is older.
                if queue.contains(where: { $0.kind == .progress && $0.slug == p.slug && $0.at < p.at }) {
                    queue.removeAll { $0.kind == .progress && $0.slug == p.slug && $0.at < p.at }
                    saveQueue()
                }
                if let done { log(done) }
            } catch {
                log("Место на сайте не сохранилось: \(errorText(error))")
                enqueue(p)
            }
        }
    }

    /// Waits until everything about the title has been sent.
    func sent(_ slug: String) async { await sending[slug]?.value }

    /// The «Просмотрено» button: a watched episode moves the site on to the
    /// next one (the last one stays, at its end); an unwatched one puts the
    /// site back on this episode, at the spot where it is now.
    /// `moveSite: false` for an episode behind the site's spot: the mark is
    /// the app's own, and the site stays on the episode it is up to.
    func setWatched(_ watched: Bool, anime: Anime, episode: Episode, next: Episode?, position: Double,
                    duration: Double, translation: Translation?, moveSite: Bool = true) {
        guard moveSite else {
            log("Сайт: серия \(episode.number) \(watched ? "отмечена" : "снята") только в приложении — сайт стоит на другой серии")
            return
        }
        if watched {
            KikuSync.shared.scrobble(anime: anime, episode: episode, manual: true)
        } else {
            KikuSync.shared.noteUnwatched(anime: anime, episode: episode)
        }
        guard enabled else {
            if Auth.shared.isLoggedIn { log("Сайт: синхронизация выключена — отметка только в приложении") }
            return
        }
        let target: Episode = watched ? (next ?? episode) : episode
        let endSpot: Double = max(duration, position)
        let seconds: Double = max(watched ? (next == nil ? endSpot : 0) : position, Self.leastSpot)
        let slug = anime.slug
        lastPush[slug] = (target.id, seconds, Date())
        if bookmarks[slug] == nil { joining.insert(slug) }
        let status = bookmarks[slug]?.status ?? Self.watchingFolder
        bookmarks[slug] = SiteBookmark(episodeId: target.id, position: seconds, status: status, updated: Date(),
                                       team: translation?.teamId, kodik: translation?.isKodik)
        send(.init(kind: .progress, slug: slug, episode: target, seconds: seconds,
                   status: status, translation: translation, at: Date()),
             done: "Сайт: серия \(episode.number) \(watched ? "отмечена просмотренной" : "снова не просмотрена") по кнопке")
    }

    // MARK: Offline

    /// A save the site didn't get (no internet), sent once it is back.
    struct Pending: Codable {
        enum Kind: String, Codable { case progress, viewed }
        var kind: Kind
        var slug: String
        var episode: Episode?
        var seconds: Double = 0
        var status: Int = 21
        var translation: Translation?
        var animeId: Int?
        var translationId: Int?
        var at: Date
    }

    @ObservationIgnored private var queue: [Pending] = {
        guard let d = UserDefaults.standard.data(forKey: "siteQueue") else { return [] }
        return (try? JSONDecoder().decode([Pending].self, from: d)) ?? []
    }()
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var flushing = false
    /// Whether the phone has internet right now, as iOS sees it.
    private(set) var online = !API.offline

    fileprivate func enqueue(_ p: Pending) {
        // Only the latest spot per title matters; every «viewed» is kept.
        if p.kind == .progress { queue.removeAll { $0.kind == .progress && $0.slug == p.slug } }
        queue.append(p)
        if queue.count > 500 { queue.removeFirst(queue.count - 500) }
        saveQueue()
        log("Отложил отправку на сайт до появления интернета (в очереди \(queue.count))")
    }

    private func saveQueue() {
        UserDefaults.standard.set(try? JSONEncoder().encode(queue), forKey: "siteQueue")
    }

    /// Watches the connection: saves made offline go out when it is back.
    func startQueue() {
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { path in
            let up = path.status == .satisfied && !API.offline
            Connection.up = up
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let s = SiteSync.shared
                    let was = s.online
                    s.online = up
                    if up && !was {
                        log("Интернет появился")
                        SiteWatch.shared.askNow()
                    }
                    if up {
                        s.flushQueue()
                        KikuSync.shared.flushQueue()
                    }
                }
            }
        }
        m.start(queue: DispatchQueue(label: "net-monitor"))
        monitor = m
    }

    /// The site's «серия просмотрена», kept for later when it doesn't go through.
    func markViewed(animeId: Int, translationId: Int, slug: String) {
        guard enabled else { return }
        Task {
            if await API.shared.markViewedResult(animeId: animeId, translationId: translationId) == false {
                enqueue(.init(kind: .viewed, slug: slug, animeId: animeId, translationId: translationId, at: Date()))
            }
        }
    }

    /// The site won't take it however often it is sent. A sign-in that ran
    /// out or a busy site is not that: the spot waits.
    nonisolated static func refusedForGood(_ status: Int) -> Bool {
        status >= 400 && status < 500 && ![401, 403, 408, 429].contains(status)
    }

    func flushQueue() {
        guard !queue.isEmpty, !flushing, online, Auth.shared.isLoggedIn else { return }
        flushing = true
        let items = queue
        Task {
            defer { flushing = false }
            log("Отправляю на сайт сохранённое без интернета: \(items.count)")
            var sent = 0
            for p in items {
                var ok = true
                switch p.kind {
                case .viewed:
                    if let a = p.animeId, let t = p.translationId {
                        ok = await API.shared.markViewedResult(animeId: a, translationId: t) != false
                    }
                case .progress:
                    guard let ep = p.episode else { break }
                    // Watched elsewhere since: the newer spot on the site stays.
                    if let b = try? await API.shared.siteBookmark(p.slug), let u = b.updated, u > p.at {
                        log("Сайт: \(p.slug) уже сохранён позже, старый прогресс не отправляю")
                        break
                    }
                    do {
                        try await API.shared.saveSiteProgress(slug: p.slug, episode: ep, seconds: p.seconds,
                                                              status: p.status, translation: p.translation)
                        bookmarks[p.slug] = SiteBookmark(episodeId: ep.id, position: p.seconds, status: p.status,
                                                         updated: Date())
                        joined(p.slug)
                    } catch let e as APIError where Self.refusedForGood(e.status) {
                        log("Сайт отказал в сохранении (\(e.localizedDescription)), убираю из очереди")
                    } catch {
                        ok = false
                    }
                }
                if !ok { break }
                sent += 1
                queue.removeAll { q in q.at == p.at && q.slug == p.slug && q.kind == p.kind }
                saveQueue()
            }
            log("Отправлено на сайт после возврата интернета: \(sent) из \(items.count)")
        }
    }

    nonisolated static func parseDate(_ s: String) -> Date? {
        ISO8601DateFormatter.lib.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
}
