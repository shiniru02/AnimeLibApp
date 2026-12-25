import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import Security
import UIKit

struct KikuCredentials: Codable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var isPersonalToken: Bool

    var isExpiredSoon: Bool {
        guard !isPersonalToken, let expiresAt else { return false }
        return Date() >= expiresAt.addingTimeInterval(-120)
    }
}

/// The episode still to come: the row under the ones that are out, and the
/// caption on a cover in the feed.
enum UpcomingRule {
    /// Kiku may go on naming an episode for hours after it came out: once it
    /// is in the list, or its time has passed, there is nothing to wait for.
    static func isComing(_ u: (at: Date, number: Int?), episodes: [Episode], now: Date = Date()) -> Bool {
        u.at > now && !isOut(u.number, episodes: episodes)
    }

    /// The feed knows only the newest episode out, from the site's updates.
    static func isComing(_ n: NextAir, newest: String?, now: Date = Date()) -> Bool {
        n.at > now && (n.number == nil || newest.flatMap { Int($0) } != n.number)
    }

    /// The next episode matters to one who has seen what is out: at most one
    /// more is left after the one they stand on.
    static func caughtUp(at index: Int, of count: Int) -> Bool { count - index <= 2 }

    static func isOut(_ number: Int?, episodes: [Episode]) -> Bool {
        guard let number else { return false }
        return episodes.contains { Int($0.number) == number }
    }
}

struct KikuTitleMapping: Codable, Hashable {
    let id: Int
    let title: String
}

struct KikuTitleMatch: Identifiable, Hashable {
    let id: Int
    let title: String
    let subtitle: String?
    let year: Int?
    let format: String?
    let episodesCount: Int?
}

struct KikuTitleMeta: Sendable {
    var otherNames: [String]
    var shikimoriId: String?
}

struct KikuError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

/// Kiku tracker integration: OAuth 2.0 + PKCE (and PAT fallback), Keychain token
/// storage with refresh rotation, automatic scrobbling, and offline queue.
@MainActor
@Observable
final class KikuSync {
    static let shared = KikuSync()

    struct PendingScrobble: Codable {
        var anime: Anime
        var episode: Episode
        var otherNames: [String]
        var shikimoriId: String?
        var at: Date
    }

    private(set) var credentials: KikuCredentials?
    private(set) var handle: String?
    private(set) var displayName: String?
    private(set) var mappings: [String: KikuTitleMapping] = [:]
    private(set) var isAuthorizing = false

    var isConnected: Bool {
        #if DEBUG
        // UI tests move titles between lists: never in a real Kiku account.
        if ProcessInfo.processInfo.arguments.contains("-UITestLists") { return false }
        #endif
        return credentials != nil
    }
    var isPersonalToken: Bool { credentials?.isPersonalToken == true }

    var accountLabel: String {
        if let handle, !handle.isEmpty { return "@\(handle)" }
        if let displayName, !displayName.isEmpty { return displayName }
        return isPersonalToken ? "Личный ключ" : "Подключён"
    }

    @ObservationIgnored private var refreshTask: Task<Void, Error>?
    @ObservationIgnored private var metaCache: [String: KikuTitleMeta] = [:]
    @ObservationIgnored private var sentAuto: Set<String> = []
    @ObservationIgnored private var queue: [PendingScrobble] = []
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var activeAuthSession: ASWebAuthenticationSession?
    @ObservationIgnored private var activeAuthContext: WebAuthPresentation?

    private static let handleKey = "kikuHandle"
    private static let displayNameKey = "kikuDisplayName"
    private static let mapKey = "kikuTitleMap"
    private static let queueKey = "kikuQueue"

    private init() {
        credentials = KikuKeychain.load()
        handle = UserDefaults.standard.string(forKey: Self.handleKey)
        displayName = UserDefaults.standard.string(forKey: Self.displayNameKey)
        if let data = UserDefaults.standard.data(forKey: Self.mapKey),
           let decoded = try? JSONDecoder().decode([String: KikuTitleMapping].self, from: data) {
            mappings = decoded
        }
        if let data = UserDefaults.standard.data(forKey: Self.queueKey),
           let decoded = try? JSONDecoder().decode([PendingScrobble].self, from: data) {
            queue = decoded
        }
    }

    // MARK: Auth (OAuth 2.0 + PKCE & PAT)

    func connectWithOAuth() async throws {
        guard !isAuthorizing else { return }
        isAuthorizing = true
        defer {
            isAuthorizing = false
            activeAuthSession = nil
            activeAuthContext = nil
        }

        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomURLSafe(24)

        var comps = URLComponents(string: Config.kikuAuthorizeURL)!
        comps.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: Config.kikuClientId),
            URLQueryItem(name: "redirect_uri", value: Config.kikuRedirectURI),
            URLQueryItem(name: "scope", value: Config.kikuScope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        guard let authURL = comps.url else {
            throw KikuError(status: 0, message: "Некорректный адрес авторизации Kiku")
        }

        let callbackURL: URL
        do {
            callbackURL = try await runWebAuthSession(url: authURL)
        } catch let err as ASWebAuthenticationSessionError where err.code == .canceledLogin {
            return
        }

        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func param(_ name: String) -> String? { items.first { $0.name == name }?.value }

        if let oauthErr = param("error") {
            let desc = param("error_description") ?? oauthErr
            throw KikuError(status: 0, message: desc)
        }
        guard param("state") == state else {
            throw KikuError(status: 0, message: "Параметр state не совпал. Попробуйте войти снова.")
        }
        guard let code = param("code"), !code.isEmpty else {
            throw KikuError(status: 0, message: "Kiku не вернул код авторизации.")
        }

        log("Kiku: получен код входа, меняю на токен")
        let tokenData = try await postForm(urlString: Config.kikuTokenURL, params: [
            ("grant_type", "authorization_code"),
            ("client_id", Config.kikuClientId),
            ("redirect_uri", Config.kikuRedirectURI),
            ("code_verifier", verifier),
            ("code", code),
        ])
        let tokenJSON = try JSON.parse(tokenData)
        guard let creds = Self.parseCredentials(tokenJSON, fallbackRefresh: nil) else {
            throw KikuError(status: 0, message: "Kiku не вернул access_token")
        }
        saveCredentials(creds)
        do {
            try await fetchAndSaveProfile()
            log("Kiku: вход выполнен (\(accountLabel))")
        } catch {
            log("Kiku: вошли, но профиль не загрузился: \(error.localizedDescription)")
        }
        flushQueue()
    }

    func connectWithPAT(_ rawToken: String) async throws {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw KikuError(status: 0, message: "Вставьте личный ключ доступа Kiku (kiku_pat_…).")
        }
        let meData = try await rawRequest(
            path: "/me",
            method: "GET",
            body: nil,
            bearer: token
        )
        let j = try JSON.parse(meData)
        let creds = KikuCredentials(accessToken: token, refreshToken: nil, expiresAt: nil, isPersonalToken: true)
        saveCredentials(creds)
        applyProfile(j)
        log("Kiku: подключён по личному ключу (\(accountLabel))")
        flushQueue()
    }

    func ensureProfile() async {
        guard isConnected, handle == nil else { return }
        try? await fetchAndSaveProfile()
    }

    func disconnect() async {
        let oldCreds = credentials
        clearLocalSession()
        guard let oldCreds else { return }
        if let rt = oldCreds.refreshToken {
            _ = try? await postForm(urlString: Config.kikuRevokeURL, params: [
                ("token", rt),
                ("client_id", Config.kikuClientId),
            ])
        } else {
            _ = try? await postForm(urlString: Config.kikuRevokeURL, params: [
                ("token", oldCreds.accessToken),
                ("client_id", Config.kikuClientId),
            ])
        }
        log("Kiku: аккаунт отключён")
    }

    // MARK: Metadata & Mapping

    func cacheMeta(slug: String, otherNames: [String], shikimoriId: String?) {
        let cleanNames = otherNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let existing = metaCache[slug]
        metaCache[slug] = KikuTitleMeta(
            otherNames: cleanNames.isEmpty ? (existing?.otherNames ?? []) : cleanNames,
            shikimoriId: shikimoriId ?? existing?.shikimoriId
        )
    }

    func mappedTitle(for slug: String) -> KikuTitleMapping? {
        mappings[slug]
    }

    func linkTitle(slug: String, id: Int, title: String) {
        mappings[slug] = KikuTitleMapping(id: id, title: title)
        persistMappings()
        log("Kiku: тайтл \(slug) привязан к «\(title)» (#\(id))")
    }

    func unlinkTitle(slug: String) {
        mappings.removeValue(forKey: slug)
        persistMappings()
        log("Kiku: привязка для \(slug) сброшена")
    }

    func searchTitles(query: String) async throws -> [KikuTitleMatch] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var comps = URLComponents(string: Config.kikuAPIBase + "/titles/search")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "type", value: "anime"),
            URLQueryItem(name: "limit", value: "15"),
        ]
        let data = try await authorizedURLRequest(url: comps.url!, method: "GET", body: nil)
        let j = try JSON.parse(data)
        let list: [JSON]
        if !j["titles"].array.isEmpty { list = j["titles"].array }
        else if !j["items"].array.isEmpty { list = j["items"].array }
        else if !j["results"].array.isEmpty { list = j["results"].array }
        else if !j["data"].array.isEmpty { list = j["data"].array }
        else { list = j.array }

        return list.compactMap { item in
            guard let id = item["id"].int else { return nil }
            let primary = item["rusName"].string
                ?? item["russian"].string
                ?? item["title"].string
                ?? item["name"].string
                ?? item["romaji"].string
                ?? "#\(id)"
            let orig = item["name"].string ?? item["romaji"].string ?? item["engName"].string
            let sub = orig != primary ? orig : nil
            return KikuTitleMatch(
                id: id,
                title: primary,
                subtitle: sub,
                year: item["year"].int,
                format: item["format"].string,
                episodesCount: item["episodesCount"].int ?? item["episodes"].int
            )
        }
    }

    // MARK: Scrobbling

    func noteUnwatched(anime: Anime, episode: Episode) {
        let epNum = Self.episodeNumber(from: episode)
        sentAuto.remove("\(anime.slug)#\(epNum)")
    }

    func scrobble(anime: Anime, episode: Episode, manual: Bool = false) {
        guard isConnected, Prefs.kikuScrobble else { return }
        let epNum = Self.episodeNumber(from: episode)
        let dedupKey = "\(anime.slug)#\(epNum)"
        if !manual {
            guard !sentAuto.contains(dedupKey) else { return }
            sentAuto.insert(dedupKey)
        }

        let cached = metaCache[anime.slug]
        if !SiteSync.shared.online {
            enqueue(PendingScrobble(
                anime: anime,
                episode: episode,
                otherNames: cached?.otherNames ?? [],
                shikimoriId: cached?.shikimoriId,
                at: Date()
            ))
            return
        }

        Task {
            var otherNames = cached?.otherNames ?? []
            var shikimoriId = cached?.shikimoriId
            if mappings[anime.slug] == nil, shikimoriId == nil || otherNames.isEmpty {
                if let fetched = await withTimeout(2.5, { await API.shared.kikuTitleMeta(anime.slug) }) ?? nil {
                    if otherNames.isEmpty { otherNames = fetched.otherNames }
                    if shikimoriId == nil { shikimoriId = fetched.shikimoriId }
                    cacheMeta(slug: anime.slug, otherNames: otherNames, shikimoriId: shikimoriId)
                }
            }
            let item = PendingScrobble(
                anime: anime,
                episode: episode,
                otherNames: otherNames,
                shikimoriId: shikimoriId,
                at: Date()
            )
            let result = await sendScrobble(item)
            switch result {
            case .done:
                break
            case .retryLater:
                if !manual { sentAuto.remove(dedupKey) }
                enqueue(item)
            case .drop(let keepDedup):
                if !keepDedup && !manual { sentAuto.remove(dedupKey) }
            }
        }
    }

    func flushQueue() {
        guard !queue.isEmpty, !flushing, SiteSync.shared.online, isConnected else { return }
        flushing = true
        let items = queue
        Task {
            defer { flushing = false }
            log("Kiku: отправляю отложенные отметки (\(items.count))")
            var sent = 0
            for p in items {
                let res = await sendScrobble(p)
                if case .retryLater = res { break }
                sent += 1
                queue.removeAll { $0.at == p.at && $0.anime.slug == p.anime.slug && $0.episode.id == p.episode.id }
                persistQueue()
            }
            if sent > 0 {
                log("Kiku: отправлено из очереди \(sent) из \(items.count)")
            }
        }
    }

    private enum SendOutcome {
        case done
        case retryLater
        case drop(keepDedup: Bool)
    }

    private func sendScrobble(_ item: PendingScrobble) async -> SendOutcome {
        guard isConnected else { return .retryLater }
        let epNum = Self.episodeNumber(from: item.episode)
        var body: [String: Any] = [
            "episode": epNum,
            "mode": "advance",
        ]

        if let mapped = mappings[item.anime.slug] {
            body["titleId"] = mapped.id
        } else {
            body["names"] = Self.buildNames(anime: item.anime, otherNames: item.otherNames)
            body["kind"] = "anime"
            if let sid = item.shikimoriId, !sid.isEmpty {
                body["externalIds"] = ["shikimori": sid]
            }
            if let fmt = Self.mapFormat(item.anime.type) {
                body["format"] = fmt
            }
            if let yearStr = item.anime.year, let year = Int(yearStr.prefix(4)) {
                body["year"] = year
            }
            // Kiku takes 1...50. "0" (specials) is refused, and "1" is what every
            // separate-title season has on AnimeLib, so it could steer the name
            // search to the first season: only 2 and up are sent.
            if let season = Int(item.episode.season.trimmingCharacters(in: .whitespaces)), season >= 2 {
                body["season"] = min(season, 50)
            }
        }

        do {
            let payload = try JSONSerialization.data(withJSONObject: body)
            let data = try await authorizedRequest(path: "/scrobble", method: "POST", body: payload)
            let j = try JSON.parse(data)
            let marked = j["marked"].bool ?? false
            let reason = j["reason"].string
            let titleObj = j["title"]
            let titleId = titleObj["id"].int
            let titleName = titleObj["rusName"].string
                ?? titleObj["russian"].string
                ?? titleObj["name"].string
                ?? titleObj["title"].string

            if marked || reason == "already_at_or_ahead" || reason == "already_completed" {
                if let titleId {
                    let display = titleName ?? item.anime.title
                    if mappings[item.anime.slug]?.id != titleId {
                        mappings[item.anime.slug] = KikuTitleMapping(id: titleId, title: display)
                        persistMappings()
                    }
                }
                if marked {
                    log("Kiku: отмечена серия \(epNum) «\(titleName ?? item.anime.title)»")
                } else {
                    log("Kiku: серия \(epNum) «\(titleName ?? item.anime.title)» уже отмечена (\(reason ?? "ok"))")
                }
                return .done
            }

            if reason == "low_confidence" || reason == "not_found" {
                log("Kiku: не удалось сопоставить «\(item.anime.title)» (\(reason ?? "?")) — можно привязать тайтл вручную на его странице")
                return .drop(keepDedup: true)
            }

            log("Kiku: ответ на отметку серии \(epNum): marked=\(marked), reason=\(reason ?? "-")")
            return .done
        } catch let e as KikuError {
            if e.status == 401 {
                return .retryLater
            }
            if e.status == 429 || e.status >= 500 || e.status == 0 {
                log("Kiku: временная ошибка (\(e.message)), отложу в очередь")
                return .retryLater
            }
            log("Kiku: отметка отклонена (\(e.status): \(e.message))")
            return .drop(keepDedup: true)
        } catch {
            log("Kiku: не удалось отправить отметку (\(error.localizedDescription)), отложу в очередь")
            return .retryLater
        }
    }

    // MARK: HTTP & Token Refresh

    private func fetchAndSaveProfile() async throws {
        let data = try await authorizedRequest(path: "/me", method: "GET", body: nil)
        let j = try JSON.parse(data)
        applyProfile(j)
    }

    private func applyProfile(_ j: JSON) {
        let root = j["user"].isObject ? j["user"] : j
        let h = root["handle"].string ?? root["username"].string
        let d = root["displayName"].string ?? root["display_name"].string ?? root["name"].string
        handle = h
        displayName = d
        if let h { UserDefaults.standard.set(h, forKey: Self.handleKey) } else { UserDefaults.standard.removeObject(forKey: Self.handleKey) }
        if let d { UserDefaults.standard.set(d, forKey: Self.displayNameKey) } else { UserDefaults.standard.removeObject(forKey: Self.displayNameKey) }
    }

    private func validAccessToken() async throws -> String {
        guard let creds = credentials else {
            throw KikuError(status: 401, message: "Kiku не подключён")
        }
        if creds.isExpiredSoon, creds.refreshToken != nil {
            try await refreshTokens()
        }
        guard let current = credentials?.accessToken else {
            throw KikuError(status: 401, message: "Нет токена Kiku")
        }
        return current
    }

    private func refreshTokens() async throws {
        if let refreshTask { return try await refreshTask.value }
        guard let rt = credentials?.refreshToken else {
            throw KikuError(status: 401, message: "Нет refresh_token Kiku")
        }
        let task = Task { try await self.performRefresh(rt) }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    private func performRefresh(_ refreshToken: String) async throws {
        log("Kiku: обновляю токен")
        do {
            let data = try await postForm(urlString: Config.kikuTokenURL, params: [
                ("grant_type", "refresh_token"),
                ("client_id", Config.kikuClientId),
                ("refresh_token", refreshToken),
            ])
            let j = try JSON.parse(data)
            guard let updated = Self.parseCredentials(j, fallbackRefresh: refreshToken) else {
                throw KikuError(status: 0, message: "Kiku не вернул новый токен")
            }
            saveCredentials(updated)
        } catch let e as KikuError where e.status == 400 || e.status == 401 {
            log("Kiku: токен больше не действителен, нужен повторный вход")
            clearLocalSession()
            throw e
        }
    }

    private func authorizedRequest(path: String, method: String, body: Data?) async throws -> Data {
        let url = URL(string: Config.kikuAPIBase + path)!
        return try await authorizedURLRequest(url: url, method: method, body: body)
    }

    private func authorizedURLRequest(url: URL, method: String, body: Data?) async throws -> Data {
        let token = try await validAccessToken()
        do {
            return try await rawURLRequest(url: url, method: method, body: body, bearer: token)
        } catch let e as KikuError where e.status == 401 {
            guard let creds = credentials, !creds.isPersonalToken, creds.refreshToken != nil else {
                if credentials?.isPersonalToken == true {
                    log("Kiku: личный ключ не принят (401)")
                }
                throw e
            }
            try await refreshTokens()
            let fresh = try await validAccessToken()
            return try await rawURLRequest(url: url, method: method, body: body, bearer: fresh)
        }
    }

    private func rawRequest(path: String, method: String, body: Data?, bearer: String) async throws -> Data {
        try await rawURLRequest(url: URL(string: Config.kikuAPIBase + path)!, method: method, body: body, bearer: bearer)
    }

    private func rawURLRequest(url: URL, method: String, body: Data?, bearer: String) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = method
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw KikuError(status: status, message: Self.extractErrorMessage(data, status: status))
        }
        return data
    }

    private func postForm(urlString: String, params: [(String, String)]) async throws -> Data {
        var comps = URLComponents()
        comps.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
        let encoded = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") ?? ""
        var req = URLRequest(url: URL(string: urlString)!, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.httpBody = Data(encoded.utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw KikuError(status: status, message: Self.extractErrorMessage(data, status: status))
        }
        return data
    }

    // MARK: Persistence & ASWebAuthenticationSession

    private func saveCredentials(_ creds: KikuCredentials) {
        credentials = creds
        KikuKeychain.save(creds)
    }

    private func clearLocalSession() {
        credentials = nil
        handle = nil
        displayName = nil
        KikuKeychain.delete()
        UserDefaults.standard.removeObject(forKey: Self.handleKey)
        UserDefaults.standard.removeObject(forKey: Self.displayNameKey)
    }

    private func enqueue(_ item: PendingScrobble) {
        queue.removeAll { $0.anime.slug == item.anime.slug && $0.episode.id == item.episode.id }
        queue.append(item)
        if queue.count > 500 { queue.removeFirst(queue.count - 500) }
        persistQueue()
        log("Kiku: отложил отметку серии \(item.episode.number) до появления сети (в очереди \(queue.count))")
    }

    // MARK: Lists

    /// Puts the title in a Kiku list: watching, planned, completed, paused,
    /// dropped or rewatching.
    func setListStatus(anime: Anime, status: String) async throws {
        guard isConnected else { throw KikuError(status: 401, message: "Kiku не подключён") }
        let id = try await kikuTitleId(for: anime)
        let body = try JSONSerialization.data(withJSONObject: ["status": status])
        do {
            _ = try await authorizedRequest(path: "/list/\(id)", method: "PATCH", body: body)
        } catch let e as KikuError where e.status == 404 {
            // Not in any list yet: the entry is made.
            _ = try await authorizedRequest(path: "/list/\(id)", method: "PUT", body: body)
        }
        log("Kiku: «\(anime.title)» теперь в списке \(status)")
    }

    func removeFromList(anime: Anime) async throws {
        guard isConnected else { throw KikuError(status: 401, message: "Kiku не подключён") }
        let id = try await kikuTitleId(for: anime)
        do {
            _ = try await authorizedRequest(path: "/list/\(id)", method: "DELETE", body: nil)
        } catch let e as KikuError where e.status == 404 {}
        log("Kiku: «\(anime.title)» убран из списков")
    }

    /// Whether there is anyone to ask for the dates.
    var knowsDates: Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "UITestNextEpisode") != nil { return true }
        #endif
        return isConnected
    }

    /// When the next episode comes out, by Kiku, and its number.
    func nextEpisode(for anime: Anime) async -> (at: Date, number: Int?)? {
        #if DEBUG
        // A test says which episode is next and in how many hours: «13:24».
        if let s = UserDefaults.standard.string(forKey: "UITestNextEpisode") {
            let p = s.split(separator: ":").compactMap { Int($0) }
            return p.count == 2 ? (Date().addingTimeInterval(Double(p[1]) * 3600), p[0]) : nil
        }
        #endif
        return (try? await askNextEpisode(anime)) ?? nil
    }

    /// The same, asked once a day: for the signs on the feed's covers.
    /// `anew`: the feed was pulled.
    func nextEpisodeToday(for anime: Anime, anew: Bool) async -> (at: Date, number: Int?)? {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "UITestNextEpisode") != nil { return await nextEpisode(for: anime) }
        #endif
        return await AirDays.shared.get(anime.slug, anew: anew) { try await self.askNextEpisode(anime) }
    }

    /// nil: Kiku knows no day. Throws when it didn't answer.
    private func askNextEpisode(_ anime: Anime) async throws -> (at: Date, number: Int?)? {
        guard isConnected else { throw KikuError(status: 401, message: "Kiku не подключён") }
        let id: Int
        do { id = try await kikuTitleId(for: anime) } catch let e as KikuError where [0, 404].contains(e.status) && TitleNames.shared.get(anime.slug) != nil {
            // Asked, and it isn't there.
            return nil
        }
        let j = try JSON.parse(try await authorizedRequest(path: "/titles/\(id)", method: "GET", body: nil))
        let t = j["title"].isObject ? j["title"] : j
        guard let s = t["nextEpisodeAt"].string,
              let at = ISO8601DateFormatter.lib.date(from: s) ?? ISO8601DateFormatter().date(from: s),
              at > Date().addingTimeInterval(-6 * 3600) else { return nil }
        return (at, t["episodesAired"].int.map { $0 + 1 })
    }

    /// The title's id on Kiku: the one linked before, or found by its Shikimori id.
    private func kikuTitleId(for anime: Anime) async throws -> Int {
        if let m = mappings[anime.slug] { return m.id }
        guard let sid = await API.shared.kikuTitleMeta(anime.slug)?.shikimoriId,
              var c = URLComponents(string: Config.kikuAPIBase + "/titles/by-external") else {
            throw KikuError(status: 0, message: "Нет в Kiku. Привяжите вручную в меню тайтла.")
        }
        c.queryItems = [URLQueryItem(name: "shikimori", value: sid)]
        let j = try JSON.parse(try await authorizedURLRequest(url: c.url!, method: "GET", body: nil))
        let t = j["title"].isObject ? j["title"] : j
        guard let id = t["id"].int else {
            throw KikuError(status: 0, message: "Нет в Kiku. Привяжите вручную в меню тайтла.")
        }
        mappings[anime.slug] = KikuTitleMapping(id: id, title: t["name"].string ?? anime.title)
        persistMappings()
        return id
    }

    /// Titles linked, or unlinked, on another device.
    func takeMappings(_ links: [String: KikuTitleMapping?]) {
        for (slug, m) in links { mappings[slug] = m }
        persistMappings()
    }

    private func persistMappings() {
        UserDefaults.standard.set(try? JSONEncoder().encode(mappings), forKey: Self.mapKey)
    }

    private func persistQueue() {
        UserDefaults.standard.set(try? JSONEncoder().encode(queue), forKey: Self.queueKey)
    }

    private func runWebAuthSession(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let context = WebAuthPresentation()
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: Config.kikuCallbackScheme
            ) { callbackURL, error in
                if let callbackURL {
                    cont.resume(returning: callbackURL)
                } else if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(throwing: KikuError(status: 0, message: "Авторизация не завершена"))
                }
            }
            session.presentationContextProvider = context
            session.prefersEphemeralWebBrowserSession = false
            self.activeAuthContext = context
            self.activeAuthSession = session
            if !session.start() {
                cont.resume(throwing: KikuError(status: 0, message: "Не удалось открыть окно входа Kiku"))
            }
        }
    }

    // MARK: Helpers

    private nonisolated static func parseCredentials(_ j: JSON, fallbackRefresh: String?) -> KikuCredentials? {
        let root = j["access_token"].isNull && j["data"].isObject ? j["data"] : j
        guard let access = root["access_token"].string else { return nil }
        let refresh = root["refresh_token"].string ?? fallbackRefresh
        let expiresIn = root["expires_in"].double ?? 0
        let expiresAt = expiresIn > 0 ? Date().addingTimeInterval(expiresIn) : nil
        return KikuCredentials(accessToken: access, refreshToken: refresh, expiresAt: expiresAt, isPersonalToken: false)
    }

    private nonisolated static func extractErrorMessage(_ data: Data, status: Int) -> String {
        if let j = try? JSON.parse(data) {
            if let desc = j["error_description"].string ?? j["message"].string ?? j["error"].string {
                return desc
            }
        }
        return "HTTP \(status)"
    }

    nonisolated static func episodeNumber(from ep: Episode) -> Int {
        let trimmed = ep.number.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = Int(trimmed), exact > 0 { return exact }
        if let num = Double(trimmed), num > 0 { return max(1, Int(num.rounded(.towardZero))) }
        return max(1, ep.itemNumber)
    }

    nonisolated static func mapFormat(_ type: String?) -> String? {
        guard let raw = type?.lowercased(), !raw.isEmpty else { return nil }
        if raw.contains("tv") || raw.contains("сериал") { return "tv" }
        if raw.contains("фильм") || raw.contains("movie") { return "movie" }
        if raw.contains("ova") { return "ova" }
        if raw.contains("ona") { return "ona" }
        if raw.contains("спешл") || raw.contains("спэшл") || raw.contains("special") { return "special" }
        return nil
    }

    nonisolated static func buildNames(anime: Anime, otherNames: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for candidate in [anime.rusName, anime.name, anime.engName] + otherNames.map({ Optional($0) }) {
            guard let raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { continue }
            let key = raw.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            out.append(raw)
            if out.count >= 5 { break }
        }
        return out.isEmpty ? [anime.title] : out
    }

    private nonisolated static func randomURLSafe(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return Data(b).base64URL
    }
}

private final class WebAuthPresentation: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            PlayerWindow.keyWindow() ?? ASPresentationAnchor()
        }
    }
}

private enum KikuKeychain {
    private static let account = "kiku.moe.token"
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "AnimeLib",
            kSecAttrAccount as String: account,
        ]
    }

    static func save(_ creds: KikuCredentials) {
        guard let data = try? JSONEncoder().encode(creds) else { return }
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load() -> KikuCredentials? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(KikuCredentials.self, from: data)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
