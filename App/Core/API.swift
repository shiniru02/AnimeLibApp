import Foundation

struct APIError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? {
        if status == 429 { return "Слишком много запросов. Попробуйте через минуту." }
        return status > 0 ? "\(message) (HTTP \(status))" : message
    }
}

/// Client for the API the website itself uses (`/api` on the *LIB hosts).
final class API {
    static let shared = API()

    let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = Self.patience
        cfg.httpAdditionalHeaders = ["User-Agent": Config.userAgent]
        session = URLSession(configuration: cfg)
    }

    func url(_ path: String, _ query: [(String, String)] = []) -> URL {
        var c = URLComponents(string: Prefs.apiHost + "/api" + path)!
        if !query.isEmpty {
            c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
            c.percentEncodedQuery = c.percentEncodedQuery?
                .replacingOccurrences(of: "[", with: "%5B")
                .replacingOccurrences(of: "]", with: "%5D")
        }
        return c.url!
    }

    func apiHeaders() -> [String: String] {
        [
            "Accept": "application/json",
            "Site-Id": String(Config.siteId),
            "Origin": Prefs.site,
            "Referer": Prefs.site + "/",
        ]
    }

    private let answers = SiteAnswers()
    let keptAnswers = KeptAnswers(folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(API.fixtures ? "site-tests" : "site"))

    /// A page asks for less than this, and once more when nothing came.
    static let patience: Double = 8

    @TaskLocal private static var onlyKept = false

    /// What the same requests brought last time, from the phone, without
    /// asking the site: to show while they are made anew. nil: not kept.
    static func kept<T>(_ work: () async throws -> T) async -> T? {
        #if DEBUG
        // UI tests see the pages as opened for the first time, unless told.
        if fixtures, !ProcessInfo.processInfo.arguments.contains("-UITestKept") { return nil }
        #endif
        return try? await $onlyKept.withValue(true, operation: work)
    }

    // MARK: Counting

    private let countLock = NSLock()
    private var asked = 0
    private let since = Date()
    private var told = false

    /// How many requests the launch took, for the log, once.
    func tellCount() {
        let line: String? = countLock.withLock {
            guard !told else { return nil }
            told = true
            return "Запросы к сайту при запуске: \(asked) за \(Int(Date().timeIntervalSince(since))) с"
        }
        if let line { log(line) }
    }

    /// GET/POST with the token, one refresh on 401; after a 429 the queue
    /// waits and asks again.
    func call(_ path: String, query: [(String, String)] = [], method: String = "GET",
              body: [String: Any]? = nil, auth: Bool = true) async throws -> JSON {
        let target = url(path, query)
        if Self.onlyKept {
            guard method == "GET", KeptAnswers.keeps(path, query),
                  let data = keptAnswers.get("+ " + target.absoluteString) ?? keptAnswers.get("- " + target.absoluteString) else {
                throw URLError(.resourceUnavailable)
            }
            return try JSON.parse(data)
        }
        // A change is always what the user just did, whoever sends it.
        let priority: SitePriority = method == "GET" ? SitePriority.current : .screen
        var token: String?
        if auth { token = await Auth.shared.accessToken() }
        let key = method == "GET" && body == nil ? (token == nil ? "- " : "+ ") + target.absoluteString : nil
        let kept = key.flatMap { SiteAnswers.keeps(path) ? $0 : nil }
        if let kept, priority == .background, let data = answers.get(kept, maxAge: SiteAnswers.fresh),
           let json = try? JSON.parse(data) { return json }
        let last = kept.flatMap { answers.get($0) }
        let payload = try body.map { try JSONSerialization.data(withJSONObject: $0) }

        func ask(_ token: String?) async throws -> SiteQueue.Answer {
            try await SiteQueue.shared.run(key: key, priority: priority, patient: last == nil) {
                var a = try await self.send(target, method: method, body: payload, token: token)
                // Requests without the account have a count of their own on the site.
                if !auth { a.left = nil }
                return a
            }
        }
        var answer = try await ask(token)
        if answer.status == 401, token != nil, (try? await Auth.shared.refresh()) != nil {
            token = await Auth.shared.accessToken()
            answer = try await ask(token)
        }
        if answer.status == 429, let last, let json = try? JSON.parse(last) {
            log("Сайт отказал (429), показываю прошлый ответ: \(path)")
            return json
        }

        let json = (try? JSON.parse(answer.data)) ?? .null
        if answer.status >= 400 {
            let message = json["message"].string ?? json["error"].string ?? HTTPURLResponse.localizedString(forStatusCode: answer.status)
            throw APIError(status: answer.status, message: message)
        }
        if let kept { answers.set(kept, answer.data) }
        if let key, KeptAnswers.keeps(path, query) { keptAnswers.set(key, answer.data) }
        return json
    }

    /// UI tests answer from files, see `fixture`.
    static var fixtures: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-UITestFixtures")
        #else
        false
        #endif
    }

    /// UI tests, «-UITestOffline»: as with no internet at all.
    static var offline: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-UITestOffline")
        #else
        false
        #endif
    }

    #if DEBUG
    /// «-UITestSilent 20»: the site says nothing for that long after the launch.
    static let silentFor = UserDefaults.standard.double(forKey: "UITestSilent")
    #endif

    /// Whether the site answers at all: one small request, asked once.
    func answers() async -> Bool {
        let a = try? await send(url("/constants", [("fields[]", "videoServers")]), method: "GET", body: nil, token: nil, again: false)
        return a.map { $0.status < 500 } ?? false
    }

    private func send(_ url: URL, method: String, body: Data?, token: String?, again: Bool = true) async throws -> SiteQueue.Answer {
        #if DEBUG
        if Self.offline { throw URLError(.notConnectedToInternet) }
        if Self.silentFor > 0, Date().timeIntervalSince(since) < Self.silentFor { throw URLError(.timedOut) }
        // «-UITestSlowEpisodes»: episode lists, dubs and spots come late.
        if ProcessInfo.processInfo.arguments.contains("-UITestSlowEpisodes"), url.path.hasPrefix("/api/episodes") || url.path.hasPrefix("/api/bookmarks") {
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
        if Self.fixtures {
            let (data, status, _) = Self.fixture(url, method: method, body: body)
            return SiteQueue.Answer(data: data, status: status, retryAfter: status == 429 ? 1 : nil)
        }
        #endif
        // A stuck question never holds a screen up. A change is given longer:
        // sent twice, the first one may have arrived too.
        var req = URLRequest(url: url, timeoutInterval: method == "GET" ? Self.patience : 15)
        req.httpMethod = method
        for (k, v) in apiHeaders() { req.setValue(v, forHTTPHeaderField: k) }
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        do {
            return try await once(req, signedIn: token != nil)
        } catch let e as URLError where again && method == "GET" && [.timedOut, .networkConnectionLost].contains(e.code) && !Task.isCancelled {
            log("Сайт не ответил, спрашиваю ещё раз: \(url.path)")
            // The connection may be the dead one: the second goes over a new one.
            await session.flush()
            return try await once(req, signedIn: token != nil)
        }
    }

    #if DEBUG
    /// Tests answer here instead of the site.
    nonisolated(unsafe) static var answerInTests: (@Sendable (URLRequest) async throws -> (Data, Int)?)?
    #endif

    private func once(_ req: URLRequest, signedIn: Bool) async throws -> SiteQueue.Answer {
        let url = req.url!, method = req.httpMethod ?? "GET"
        countLock.withLock { asked += 1 }
        #if DEBUG
        if let r = try await Self.answerInTests?(req) { return SiteQueue.Answer(data: r.0, status: r.1) }
        #endif
        let started = Date()
        do {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            let left = http?.value(forHTTPHeaderField: "X-RateLimit-Remaining").flatMap { Int($0) }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            log("\(method) \(url.path)\(url.query.map { "?" + $0.prefix(80) } ?? "") → \(status) (\(ms) мс\(signedIn ? ", с входом" : "")\(left.map { ", ещё \($0)" } ?? ""))")
            return SiteQueue.Answer(data: data, status: status, left: left,
                                    retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0) })
        } catch {
            log("\(method) \(url.path) → ошибка: \(error.localizedDescription)")
            throw error
        }
    }

    #if DEBUG
    /// UI tests: answers saved in App/Fixtures instead of the site; nothing is
    /// sent, so no list or mark on the site changes. Missing: 404.
    private static func fixture(_ url: URL, method: String, body: Data?) -> (Data, Int, HTTPURLResponse?) {
        var name = "api" + url.path.replacingOccurrences(of: "/api", with: "", options: .anchored)
            .replacingOccurrences(of: "/", with: "_")
        if let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "anime_id" })?.value { name += "_" + id }
        // The site refusing episode lists, as when too much was asked of it.
        if ProcessInfo.processInfo.arguments.contains("-UITestRefuseEpisodes"), url.path == "/api/episodes" {
            return (Data("{}".utf8), 429, nil)
        }
        if let lists = FixtureLists.answer(url, method: method, body: body) { return (lists.0, lists.1, nil) }
        guard method == "GET", let file = Bundle.main.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: file) else {
            log("Фикстура: нет \(method) \(name)")
            return (Data("{}".utf8), 404, nil)
        }
        return (data, 200, nil)
    }
    #endif

    // MARK: - Catalog

    enum Sort: String, CaseIterable, Identifiable {
        case views, rate_avg, last_episode_at, created_at
        var id: String { rawValue }
        var title: String {
            switch self {
            case .views: return "Популярные"
            case .rate_avg: return "По рейтингу"
            case .last_episode_at: return "Новые серии"
            case .created_at: return "Новинки"
            }
        }
    }

    func catalog(page: Int, query: String?, sort: Sort?, genre: Int? = nil,
                 airing: Bool = false) async throws -> (items: [Anime], hasNext: Bool) {
        var q: [(String, String)] = [("page", String(page))]
        // Status 1 on the site: airing now.
        if airing { q.append(("status[]", "1")) }
        if let query, !query.isEmpty { q.append(("q", query)) }
        if let sort { q += [("sort_by", sort.rawValue), ("sort_type", "desc")] }
        if let genre { q.append(("genres[]", String(genre))) }
        q += ["rate_avg", "rate", "releaseDate"].map { ("fields[]", $0) }
        let json = try await call("/anime", query: q)
        let items = json["data"].array.compactMap(Anime.init)
        let links = json["links"]
        let hasNext = links.isObject ? links["next"].string != nil : items.count >= 60
        return (items, hasNext)
    }

    /// The same catalog page's AniList ids, by slug. The site leaves them
    /// out for a signed-in user, so this one goes without the token.
    func anilistIds(page: Int = 1, sort: Sort?, airing: Bool = false) async -> [String: Int] {
        var q: [(String, String)] = [("page", String(page))]
        if airing { q.append(("status[]", "1")) }
        if let sort { q += [("sort_by", sort.rawValue), ("sort_type", "desc")] }
        guard let json = try? await call("/anime", query: q, auth: false) else { return [:] }
        var out: [String: Int] = [:]
        for j in json["data"].array {
            if let slug = j["slug_url"].string ?? j["slug"].string, let id = j["anilist_id"].int { out[slug] = id }
        }
        return out
    }

    /// Titles with freshly added episodes, newest first (15 a page), with
    /// the number of the episode that came.
    func latestUpdates(page: Int) async throws -> [LatestUpdate] {
        let json = try await call("/latest-updates", query: [("page", String(page))])
        return json["data"].array.compactMap(LatestUpdate.init)
    }

    /// The site's collections (подборки) of titles. The answer's shape is
    /// read loosely; when it isn't what we expect, the feed hides the row
    /// and the log shows what came.
    func collections(page: Int = 1) async throws -> [FeedCollection] {
        let json = try await call("/collections", query: [("page", String(page))])
        let list = json.data.array
        let found = list.compactMap(FeedCollection.init)
        if found.isEmpty {
            log("Подборки: не разобрал ответ (\(list.count) записей, ключи \(json.data.keys.sorted().prefix(12)), первая запись \(list.first?.keys.sorted().prefix(16) ?? []))")
        }
        return found
    }

    /// Every title in one collection, wherever the answer puts them.
    func collection(_ id: Int) async throws -> [Anime] {
        let json = try await call("/collections/\(id)")
        let items = JSON.findAnime(json.data)
        if items.isEmpty { log("Подборка \(id): тайтлов не нашёл (ключи \(json.data.keys.sorted().prefix(16)))") }
        return items
    }

    private static let detailFields = ["summary", "releaseDate", "background", "episodes_count", "otherNames", "teams", "genres"]

    func details(_ slug: String) async throws -> AnimeDetails {
        // shikimori_href comes without asking; asking for it is refused with 422.
        let json = try await call("/anime/\(slug)", query: Self.detailFields.map { ("fields[]", $0) })
        guard let d = AnimeDetails(json.data) else { throw APIError(status: 0, message: "Не удалось прочитать тайтл") }
        if !Self.onlyKept { TitleNames.shared.set(slug, KikuTitleMeta(otherNames: d.otherNames, shikimoriId: d.shikimoriId)) }
        return d
    }

    /// How many episodes a title will have, asked once a day.
    func plannedEpisodes(_ slug: String) async -> Int? {
        let target = url("/anime/\(slug)", Self.detailFields.map { ("fields[]", $0) }).absoluteString
        if let data = keptAnswers.get("+ " + target, maxAge: 86_400) ?? keptAnswers.get("- " + target, maxAge: 86_400),
           let json = try? JSON.parse(data), let d = AnimeDetails(json.data) {
            return d.plannedEpisodes
        }
        return (try? await details(slug))?.plannedEpisodes
    }

    /// The title's page as it came last in this launch, to show at once
    /// while it is asked again.
    func keptDetails(_ slug: String) -> AnimeDetails? {
        let target = url("/anime/\(slug)", Self.detailFields.map { ("fields[]", $0) }).absoluteString
        for who in ["+ ", "- "] {
            if let data = answers.get(who + target), let json = try? JSON.parse(data), let d = AnimeDetails(json.data) {
                return d
            }
        }
        return nil
    }

    func kikuTitleMeta(_ slug: String) async -> KikuTitleMeta? {
        if let known = TitleNames.shared.get(slug) { return known }
        let fields = ["otherNames"]
        guard let json = try? await call("/anime/\(slug)", query: fields.map { ("fields[]", $0) }) else { return nil }
        let d = json.data
        guard d.isObject else { return nil }
        let meta = KikuTitleMeta(
            otherNames: d["otherNames"].array.compactMap(\.string),
            shikimoriId: AnimeDetails.extractShikimoriId(d["shikimori_href"].string)
        )
        TitleNames.shared.set(slug, meta)
        return meta
    }

    /// The episode list for a sign on a cover: the one on the phone while
    /// the user's list says nothing has come out since.
    func episodesUnlessChanged(_ slug: String) async throws -> [Episode] {
        let stamp = await SiteSync.shared.listed[slug]?.stamp
        let key = "episodes of \(slug)"
        if let stamp, keptAnswers.get(key, maxAge: 3 * 86_400) == Data(stamp.utf8),
           let list = try? await Self.$onlyKept.withValue(true, operation: { try await episodes(slug) }), !list.isEmpty {
            return list
        }
        let list = try await episodes(slug)
        if let stamp, !list.isEmpty { keptAnswers.set(key, Data(stamp.utf8)) }
        return list
    }

    func episodes(_ slug: String) async throws -> [Episode] {
        let json = try await call("/episodes", query: [("anime_id", slug)])
        return json.data.array.enumerated()
            .compactMap { Episode($0.element, index: $0.offset) }
            .sorted { $0.itemNumber < $1.itemNumber }
    }

    /// Episode with its translations; `animeId` is the numeric title id.
    func episode(_ id: Int) async throws -> (animeId: Int?, translations: [Translation]) {
        if let hit = episodeCache.get(id) { return hit }
        let json = try await call("/episodes/\(id)").data
        let r = (animeId: json["anime_id"].int, translations: json["players"].array.compactMap(Translation.init))
        episodeCache.set(id, r)
        return r
    }

    #if DEBUG
    /// Tests: the site's answer about an episode.
    func answerForTests(_ id: Int, _ translations: [Translation]) { episodeCache.set(id, (animeId: nil, translations: translations)) }
    #endif

    /// Signing in or out changes which videos the site gives: answers kept
    /// from before are dropped.
    func forgetEpisodes() { episodeCache.clear() }

    /// Episode answers for a couple of minutes, so the title page can fetch
    /// the one to continue ahead of the tap, and frames reuse it too.
    private let episodeCache = EpisodeCache()

    private let serverList = ServerList()

    /// Asked once per launch (several callers at once share the one
    /// request); the last answer is kept between launches and used at once.
    func videoServers() async -> [VideoServer] {
        await serverList.get { await self.fetchServers() }
    }

    private func fetchServers() async -> [VideoServer] {
        do {
            // Whoever asked first, a video may be waiting for it.
            let json = try await SitePriority.$current.withValue(.screen) {
                try await call("/constants", query: [("fields[]", "videoServers")], auth: false)
            }
            let servers = json.data["videoServers"].array.compactMap { s -> VideoServer? in
                guard let id = s["id"].string, let url = s["url"].string else { return nil }
                let sites = s["site_ids"].array.compactMap { $0.int }
                guard sites.isEmpty || sites.contains(Config.siteId) else { return nil }
                return VideoServer(id: id, url: url)
            }
            if !servers.isEmpty {
                UserDefaults.standard.set(servers.map { [$0.id, $0.url] }, forKey: "videoServers")
                return servers
            }
        } catch {
            log("Список видеосерверов: \(error.localizedDescription)")
        }
        return Config.fallbackVideoServers
    }

    #if DEBUG
    /// Tests: the servers of the files that begin with «/test-».
    nonisolated(unsafe) static var testServers: [String]?
    #endif

    /// Candidate file addresses for a quality: the translation's own server first.
    func videoURLs(_ t: Translation, _ q: Translation.Quality) async -> [URL] {
        var href = q.href
        if href.hasPrefix("//") { href = "https:" + href }
        if href.hasPrefix("http") { return URL.lib(href).map { [$0] } ?? [] }
        #if DEBUG
        if let bases = Self.testServers, href.hasPrefix("/test-") { return bases.compactMap { URL(string: $0 + href) } }
        #endif
        let preferred = t.videoDomain ?? "main"
        let servers = await videoServers().sorted { ($0.id == preferred ? 0 : 1) < ($1.id == preferred ? 0 : 1) }
        var seen = Set<String>()
        var urls: [URL] = []
        for s in servers + Config.fallbackVideoServers {
            var base = s.url
            if base.hasSuffix("/") && href.hasPrefix("/") { base.removeLast() }
            let full = base + href
            guard let u = URL.lib(full) else { continue }
            let hostKey = u.host ?? full
            guard !seen.contains(hostKey) else { continue }
            seen.insert(hostKey)
            urls.append(u)
        }
        return urls
    }

    /// What the site sends once an episode is watched. nil: the site
    /// refused it (no use sending it again); false: no connection.
    @discardableResult
    func markViewedResult(animeId: Int, translationId: Int) async -> Bool? {
        do {
            _ = try await call("/anime/\(animeId)/players/\(translationId)/view", method: "POST", body: [:])
            return true
        } catch let e as APIError where e.status != 429 {
            log("Отметка просмотра: \(e.localizedDescription)")
            return nil
        } catch {
            log("Отметка просмотра: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Account

    func me() async throws -> (id: Int, name: String) {
        let d = try await call("/auth/me").data
        guard let id = d["id"].int else { throw APIError(status: 0, message: "Нет данных пользователя") }
        return (id, d["username"].string ?? "")
    }

    func folders(userId: Int) async throws -> [BookmarkFolder] {
        let d = try await call("/bookmarks/folder/\(userId)").data
        let all = d.array.compactMap { f -> (BookmarkFolder, [Int])? in
            guard let id = f["id"].int else { return nil }
            let sites = f["site_ids"].array.compactMap { $0.int }
            let count = f["count"].int ?? f["meta"]["count"].int ?? f["bookmarks_count"].int
            return (BookmarkFolder(id: id, name: f["name"].string ?? "Папка \(id)", count: count), sites)
        }
        var parts: [String] = []
        for (folder, sites) in all {
            let count = folder.count.map { String($0) } ?? "?"
            let siteList = sites.map { String($0) }.joined(separator: ",")
            parts.append("\(folder.name) \(count) [\(siteList)]")
        }
        log("Списки аккаунта: " + parts.joined(separator: "; "))
        // Lists made for AnimeLib (site 5); lists with no site set show everywhere.
        let mine = all.filter { $0.1.isEmpty || $0.1.contains(Config.siteId) }.map { $0.0 }
        return mine.isEmpty ? all.map { $0.0 } : mine
    }

    /// A new list of the user's on the site, as the site's «Создать новую папку».
    func createFolder(name: String) async throws -> BookmarkFolder {
        let d = try await call("/bookmarks/folder", method: "POST", body: ["name": name]).data
        guard let id = d["id"].int else { throw APIError(status: 0, message: "Сайт не вернул новый список") }
        return BookmarkFolder(id: id, name: d["name"].string ?? name, count: 0)
    }

    func deleteFolder(_ id: Int) async throws {
        _ = try await call("/bookmarks/folder/\(id)", method: "DELETE")
    }

    func bookmarks(userId: Int, folder: Int, page: Int) async throws -> (items: [Anime], hasNext: Bool) {
        // Folder 0 is "Все": every list at once. The site sends the 0 too, and
        // without it refuses the request (422, seen 2026-12-24).
        let sentAt = Date()
        let json = try await call("/bookmarks", query: [("user_id", String(userId)), ("page", String(page)),
                                                        ("sort_by", "updated_at"), ("sort_type", "desc"),
                                                        ("status", String(folder))])
        let list = json["data"].array
        // Each comes with its spot: no need to ask title by title.
        if !Self.onlyKept { await SiteSync.shared.take(list, askedAt: sentAt) }
        let items = list.compactMap { Anime($0["media"]) }
        return (items, json["links"]["next"].string != nil)
    }
}

private final class EpisodeCache: @unchecked Sendable {
    typealias Value = (animeId: Int?, translations: [Translation])
    private let lock = NSLock()
    private var items: [Int: (at: Date, value: Value)] = [:]

    func get(_ id: Int) -> Value? {
        lock.lock(); defer { lock.unlock() }
        guard let e = items[id], Date().timeIntervalSince(e.at) < 120 else { return nil }
        return e.value
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        items.removeAll()
    }

    func set(_ id: Int, _ value: Value) {
        lock.lock(); defer { lock.unlock() }
        if items.count > 300 { items.removeAll() }
        items[id] = (Date(), value)
    }
}

/// The video servers, kept for the whole launch and between launches.
private actor ServerList {
    private var cached: [VideoServer]?
    private var task: Task<[VideoServer], Never>?

    func get(_ fetch: @escaping @Sendable () async -> [VideoServer]) async -> [VideoServer] {
        if let cached { return cached }
        if let saved = UserDefaults.standard.array(forKey: "videoServers") as? [[String]] {
            let list = saved.compactMap { $0.count == 2 ? VideoServer(id: $0[0], url: $0[1]) : nil }
            if !list.isEmpty {
                cached = list
                // Asked again in the background, for the next launch.
                Task(priority: .utility) { _ = await fetch() }
                return list
            }
        }
        if let task { return await task.value }
        let t = Task { await fetch() }
        task = t
        let list = await t.value
        task = nil
        if list != Config.fallbackVideoServers { cached = list }
        return list
    }
}

#if DEBUG
/// UI tests, «-UITestLists»: an account whose lists live in memory. As on the
/// site, a request that names no list is refused.
private enum FixtureLists {
    static let on = ProcessInfo.processInfo.arguments.contains("-UITestLists")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var listed: [(slug: String, status: Int)] = []
    nonisolated(unsafe) private static var seeded = false

    private static func file(_ name: String) -> [String: Any]? {
        Bundle.main.url(forResource: name, withExtension: "json").flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    static func answer(_ url: URL, method: String, body: Data?) -> (Data, Int)? {
        guard on, url.path.hasPrefix("/api/bookmarks") else { return nil }
        lock.lock(); defer { lock.unlock() }
        let titles = file("api_anime")?["data"] as? [[String: Any]] ?? []
        if !seeded {
            seeded = true
            if let slug = titles.last?["slug_url"] as? String { listed = [(slug, 22)] }
        }
        func json(_ o: Any, _ status: Int = 200) -> (Data, Int) {
            ((try? JSONSerialization.data(withJSONObject: o)) ?? Data(), status)
        }
        if method == "POST" {
            guard let o = body.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                  let slug = o["media_slug"] as? String,
                  let status = (o["bookmark"] as? [String: Any])?["status"] as? Int else { return json([String: Any](), 422) }
            listed.removeAll { $0.slug == slug }
            listed.insert((slug, status), at: 0)
            return json(["data": [String: Any]()], 201)
        }
        if url.path.hasPrefix("/api/bookmarks/folder/") {
            return json(["data": [(21, "Смотрю"), (22, "Запланировано")].map { id, name in
                ["id": id, "name": name, "site_ids": [5], "count": listed.filter { $0.status == id }.count] as [String: Any]
            }])
        }
        let status = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "status" }?.value.flatMap { Int($0) }
        guard let status else { return json(["message": "client error"], 422) }
        let media = listed.filter { status == 0 || $0.status == status }.compactMap { one in
            titles.first { $0["slug_url"] as? String == one.slug } ?? file("api_anime_\(one.slug)")?["data"] as? [String: Any]
        }
        return json(["data": media.map { ["media": $0] }, "links": [String: Any]()])
    }
}
#endif
