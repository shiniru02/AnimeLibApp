import Foundation

/// Fetches OP/ED/recap timestamps purely from open APIs (0 MB video traffic):
/// 1. AniSkip (via MAL id from AniList or AniLibria)
/// 2. AniLibria API v1 (Russian dub releases with OP/ED marks)
/// 3. Anime-Skip GraphQL API
actor OpenSkips {
    static let shared = OpenSkips()

    /// Every request goes through here; tests answer it themselves.
    nonisolated(unsafe) static var network: (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }

    struct CachedEpisodeSkips: Codable {
        var opening: ClosedRange<Double>?
        var ending: ClosedRange<Double>?
        var intro: ClosedRange<Double>?
        var sourceDuration: Double?
    }

    private var malCache: [String: Int]
    private var missMal: Set<String> = []
    private var anilibriaEpisodes: [String: [Int: (op: (Double, Double)?, ed: (Double, Double)?, dur: Double?)]] = [:]
    private var anilibriaMiss: Set<String> = []
    private var animeSkipEpisodes: [String: [Int: [SkipSegment]]] = [:]
    private var animeSkipMiss: Set<String> = []
    private var episodeCache: [String: [SkipSegment]] = [:]
    private var kodikCache: [String: [SkipSegment]] = [:]

    /// Requests that got no answer: what came of a look with one of them says
    /// nothing about the title, and it is asked again next time.
    private var unanswered = 0

    private func ask(_ req: URLRequest) async -> (Data, URLResponse)? {
        guard let r = try? await Self.network(req) else { unanswered += 1; return nil }
        if let status = (r.1 as? HTTPURLResponse)?.statusCode, status == 429 || status >= 500 { unanswered += 1 }
        return r
    }

    private init() {
        malCache = SkipDetector.loadJSON("malids.json") ?? [:]
    }

    /// «Пересчитать»: the bases are asked again for this episode.
    func forget(slug: String, episodeId: Int) {
        episodeCache = episodeCache.filter { !$0.key.hasPrefix("\(slug)-\(episodeId)-") }
        kodikCache = kodikCache.filter { !$0.key.hasPrefix("\(episodeId)-") }
    }

    /// Returns opening/ending/recap segments immediately from Kodik players of the episode
    /// and/or open APIs (AniSkip, AniLibria, Anime-Skip).
    func segments(anime: Anime, episode: Episode, target: Translation? = nil,
                  kodikCandidates: [Translation] = [], duration: Double = 0, introEnd: Double? = nil) async -> [SkipSegment] {
        guard let epNum = Self.episodeNumber(episode.number) else { return [] }
        let cacheKey = "\(anime.slug)-\(episode.id)-\(target?.teamId ?? 0)-\(Int(duration.rounded()))"
        if let hit = episodeCache[cacheKey] { return hit }
        let before = unanswered

        // 1. Kodik embed pages (fastest for Russian dubs and fresh ongoings).
        // Only this dub's own marks: another release is cut differently
        // (One Piece 782 got the subtitles' ending a minute off). Even this
        // dub's are hints until this file's sound confirms them: Kodik's
        // borders are often rough.
        var fromKodik: [SkipSegment] = []
        if !kodikCandidates.isEmpty {
            fromKodik = await fetchKodik(episodeId: episode.id, target: target,
                                         candidates: Self.ownKodik(kodikCandidates, for: target), duration: duration, own: true)
                .map(\.asHint)
            if !fromKodik.isEmpty {
                episodeCache[cacheKey] = fromKodik
                return fromKodik
            }
        }

        // 2. Open APIs (AniSkip via MAL id, AniLibria, Anime-Skip).
        let malId = await resolveMalId(anime: anime)

        async let aniSkipTask: [SkipSegment] = malId != nil
            ? fetchAniSkip(malId: malId!, epNum: epNum, epLabel: episode.number, duration: duration, introEnd: introEnd)
            : []
        async let libriaTask: [SkipSegment] = fetchAniLibria(anime: anime, malId: malId, epNum: epNum, duration: duration, introEnd: introEnd)
        async let animeSkipTask: [SkipSegment] = fetchAnimeSkip(anime: anime, epNum: epNum, duration: duration, introEnd: introEnd)

        let fromAniSkip = await aniSkipTask
        let fromLibria = await libriaTask
        let fromAnimeSkip = await animeSkipTask

        // AniLibria's marks are its own release's: for its dub they are exact.
        if let target, Self.isLibria(target), !fromLibria.isEmpty {
            let own = fromLibria.map { SkipSegment(kind: $0.kind, from: $0.from, to: $0.to, source: $0.source) }
            episodeCache[cacheKey] = own
            return own
        }

        let merged = Self.pick([fromAniSkip, fromKodik, fromLibria, fromAnimeSkip])
        if unanswered == before { episodeCache[cacheKey] = merged }
        return merged
    }

    /// One mark of each kind from lists in order of trust. Where they
    /// disagree about the opening, the one that ends where a recap begins
    /// wins: two sources agree on that border.
    nonisolated static func pick(_ lists: [[SkipSegment]]) -> [SkipSegment] {
        let all = Array(lists.joined())
        // A recap ends where another source starts the next part; one left
        // longer than any recap is broken (Anime-Skip runs it to the credits
        // when nothing is marked between).
        let lists = lists.map { list in
            list.compactMap { s -> SkipSegment? in
                guard s.kind == .recap else { return s }
                let next = all.filter { $0.kind != .recap && $0.from > s.from + 5 && $0.from < s.to }.map(\.from).min()
                let cut = SkipSegment(kind: .recap, from: s.from, to: next ?? s.to, hint: s.hint, source: s.source)
                return SkipSegment.plausible(cut) ? cut : nil
            }
        }
        var combined: [SkipSegment] = []
        for list in lists {
            for seg in list {
                let hasKind = combined.contains { $0.kind == seg.kind }
                let overlaps = combined.contains { min($0.to, seg.to) - max($0.from, seg.from) > 5 }
                if !hasKind && !overlaps { combined.append(seg) }
            }
        }
        if let recap = combined.first(where: { $0.kind == .recap }) {
            let fits = lists.joined().filter { $0.kind == .opening && abs($0.to - recap.from) <= 10 }
            if let best = fits.max(by: { $0.to - $0.from < $1.to - $1.from }),
               !combined.contains(where: { $0 == best }) {
                combined.removeAll { $0.kind == .opening }
                combined.append(best)
            }
        }
        return SkipDetector.merge(combined)
    }

    // MARK: - 0. Kodik page timestamps

    /// Where the ending starts by Kodik's marks of this dub. Another dub's or
    /// the subtitles' may stand minutes earlier: One Piece 801 left at 19:43
    /// counted as watched by the subtitles' 20:00, its own ending is at 23:18.
    func kodikEnding(episodeId: Int, target: Translation?, candidates: [Translation], duration: Double) async -> Double? {
        await fetchKodik(episodeId: episodeId, target: target, candidates: candidates, duration: duration)
            .first { $0.kind == .ending && !$0.isHint }?.from
    }

    private func fetchKodik(episodeId: Int, target: Translation?, candidates: [Translation], duration: Double, own: Bool = false) async -> [SkipSegment] {
        let key = "\(episodeId)-\(target?.teamId ?? 0)\(own ? "-own" : "")"
        if let hit = kodikCache[key] { return hit }

        let ordered = Self.orderKodik(candidates, for: target)
        // Check up to 4 candidates sequentially (usually the 1st or 2nd succeeds in ~150 ms).
        for k in ordered.prefix(4) {
            guard let src = k.src, let url = URL.lib(src) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 5)
            req.setValue(Prefs.site + "/", forHTTPHeaderField: "Referer")
            req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = await ask(req),
                  let http = resp as? HTTPURLResponse, http.statusCode == 200 else { continue }
            let html = String(decoding: data, as: UTF8.self)
            // Another dub's or the subtitles' cut may differ from this one.
            let same = target.map { Self.sameDub(k, $0) } ?? false
            let segs = Self.parseKodikHTML(html, duration: duration).map { (same ? $0 : $0.asHint).from("Kodik · \(k.releaseName)") }
            if !segs.isEmpty {
                kodikCache[key] = segs
                log("Kodik метки (\(k.team)): \(SkipDetector.describe(segs))")
                return segs
            }
        }
        return []
    }

    static func isLibria(_ t: Translation) -> Bool {
        let team = t.team.lowercased()
        return team.contains("anilibria") || team.contains("aniliberty")
    }

    static func sameDub(_ k: Translation, _ t: Translation) -> Bool {
        (t.teamId != nil && k.teamId == t.teamId) || k.team.lowercased() == t.team.lowercased()
    }

    /// The Kodik players whose skip marks count: this dub's only.
    static func ownKodik(_ list: [Translation], for target: Translation?) -> [Translation] {
        guard let target else { return [] }
        return orderKodik(list, for: target).filter { sameDub($0, target) }
    }

    static func orderKodik(_ list: [Translation], for target: Translation?) -> [Translation] {
        let kodiks = list.filter { $0.isKodik && $0.src != nil }
        guard let target else {
            return kodiks.sorted { ($0.isSubs ? 0 : 1, -$0.views) < ($1.isSubs ? 0 : 1, -$1.views) }
        }
        let targetTeam = target.team.lowercased()
        let hasDeep = targetTeam.contains("deep")
        func rank(_ k: Translation) -> (Int, Int, Int) {
            if target.teamId != nil && k.teamId == target.teamId { return (0, 0, -k.views) }
            if k.team.lowercased() == targetTeam { return (0, 1, -k.views) }
            if hasDeep && k.team.lowercased().contains("deep") { return (1, 0, -k.views) }
            if k.isSubs { return (2, 0, -k.views) }
            return (3, 0, -k.views)
        }
        return kodiks.sorted { rank($0) < rank($1) }
    }

    static func parseKodikHTML(_ html: String, duration: Double) -> [SkipSegment] {
        guard let range = html.range(of: "parseSkipButton(\"") else { return [] }
        let rest = html[range.upperBound...]
        guard let endQuote = rest.firstIndex(of: "\"") else { return [] }
        let raw = String(rest[..<endQuote]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return [] }

        let refDur = duration > 120 ? duration : 1400
        var out: [SkipSegment] = []
        for part in raw.split(separator: ",") {
            let bounds = part.split(separator: "-")
            guard bounds.count == 2,
                  let from = parseClock(String(bounds[0])),
                  let to = parseClock(String(bounds[1])),
                  to > from + 5 else { continue }
            let kind: SkipSegment.Kind = from >= refDur * 0.45 ? .ending : .opening
            out.append(SkipSegment(kind: kind, from: from, to: to))
        }
        return SkipDetector.merge(out)
    }

    private static func parseClock(_ s: String) -> Double? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 1: return parts[0]
        case 2: return parts[0] * 60 + parts[1]
        case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default: return nil
        }
    }

    // MARK: - 1. AniSkip

    private func fetchAniSkip(malId: Int, epNum: Int, epLabel: String, duration: Double, introEnd: Double?) async -> [SkipSegment] {
        let url = URL(string: "https://api.aniskip.com/v2/skip-times/\(malId)/\(epNum)?types=op&types=ed&types=recap&types=mixed-op&episodeLength=0")!
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("AnimeLibApp/1.8", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = await ask(req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSON.parse(data),
              json["found"].bool == true else {
            return []
        }

        let results = json["results"].array
        guard !results.isEmpty else { return [] }

        let origLen = results.compactMap { $0["episodeLength"].double }.first { $0 > 60 }
        let offset = Self.computeOffset(duration: duration, origLength: origLen, introEnd: introEnd)

        var out: [SkipSegment] = []
        for item in results {
            let type = item["skipType"].string ?? ""
            let from = item["interval"]["startTime"].double
            let to = item["interval"]["endTime"].double
            guard let from, let to, to > from + 5 else { continue }
            let kind: SkipSegment.Kind
            switch type {
            case "op", "mixed-op": kind = .opening
            case "recap": kind = .recap
            case "ed": kind = .ending
            default: continue
            }
            let adjFrom = max(0, from + offset)
            let adjTo = duration > 0 ? min(duration, to + offset) : (to + offset)
            guard adjTo > adjFrom + 5 else { continue }
            let seg = SkipSegment(kind: kind, from: adjFrom, to: adjTo, hint: true, source: "AniSkip")
            let overlaps = out.contains { min($0.to, seg.to) - max($0.from, seg.from) > 5 }
            if !overlaps { out.append(seg) }
        }
        let merged = SkipDetector.merge(out)
        if !merged.isEmpty {
            let shiftNote = offset > 0.5 ? String(format: " (сдвиг +%.0f с)", offset) : ""
            log("AniSkip: серия \(epLabel)\(shiftNote) → \(SkipDetector.describe(merged))")
        }
        return merged
    }

    // MARK: - 2. AniLibria API v1

    private func fetchAniLibria(anime: Anime, malId: Int?, epNum: Int, duration: Double, introEnd: Double?) async -> [SkipSegment] {
        if anilibriaEpisodes[anime.slug] == nil && !anilibriaMiss.contains(anime.slug) {
            await loadAniLibriaRelease(anime: anime, malId: malId)
        }
        guard let ep = anilibriaEpisodes[anime.slug]?[epNum] else { return [] }
        let offset = Self.computeOffset(duration: duration, origLength: ep.dur, introEnd: introEnd)
        var out: [SkipSegment] = []
        if let op = ep.op, op.1 > op.0 + 5 {
            let from = max(0, op.0 + offset)
            let to = duration > 0 ? min(duration, op.1 + offset) : (op.1 + offset)
            if to > from + 5 { out.append(SkipSegment(kind: .opening, from: from, to: to, hint: true, source: "AniLibria")) }
        }
        if let ed = ep.ed, ed.1 > ed.0 + 5 {
            let from = max(0, ed.0 + offset)
            let to = duration > 0 ? min(duration, ed.1 + offset) : (ed.1 + offset)
            if to > from + 5 { out.append(SkipSegment(kind: .ending, from: from, to: to, hint: true, source: "AniLibria")) }
        }
        if !out.isEmpty {
            log("AniLibria API: серия \(epNum) → \(SkipDetector.describe(out))")
        }
        return out
    }

    private func loadAniLibriaRelease(anime: Anime, malId: Int?) async {
        let before = unanswered
        let queries = Self.titleCandidates(anime)
        var matchedReleaseId: Int?
        for q in queries {
            guard let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://anilibria.top/api/v1/app/search/releases?query=\(encoded)") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 6)
            req.setValue("AnimeLibApp/1.8", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = await ask(req),
                  let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try? JSON.parse(data) else { continue }
            let list = json.array
            if list.isEmpty { continue }

            // Prefer exact shikimori/mal id match, otherwise strong title match.
            if let malId, let byId = list.first(where: { $0["shikimori"]["id"].int == malId }) {
                matchedReleaseId = byId["id"].int
                break
            }
            let normalizedQuery = Self.normalize(q)
            if let byName = list.first(where: { item in
                let names = [item["name"]["main"].string, item["name"]["english"].string, item["name"]["alternative"].string]
                    .compactMap { $0.map(Self.normalize) }
                return names.contains { $0 == normalizedQuery || $0.contains(normalizedQuery) || normalizedQuery.contains($0) }
            }) {
                matchedReleaseId = byName["id"].int
                if let sid = byName["shikimori"]["id"].int, malCache[anime.slug] == nil {
                    malCache[anime.slug] = sid
                    SkipDetector.saveJSON(malCache, "malids.json")
                    await SyncItems.shared.changed(.skips)
                }
                break
            }
        }

        guard let rid = matchedReleaseId,
              let detURL = URL(string: "https://anilibria.top/api/v1/anime/releases/\(rid)") else {
            if unanswered == before { anilibriaMiss.insert(anime.slug) }
            return
        }
        var req = URLRequest(url: detURL, timeoutInterval: 6)
        req.setValue("AnimeLibApp/1.8", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = await ask(req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSON.parse(data) else {
            if unanswered == before { anilibriaMiss.insert(anime.slug) }
            return
        }

        var map: [Int: (op: (Double, Double)?, ed: (Double, Double)?, dur: Double?)] = [:]
        for e in json["episodes"].array {
            guard let ord = e["ordinal"].int ?? e["sort_order"].int else { continue }
            let dur = e["duration"].double
            let op: (Double, Double)? = {
                guard let a = e["opening"]["start"].double, let b = e["opening"]["stop"].double, b > a else { return nil }
                return (a, b)
            }()
            let ed: (Double, Double)? = {
                guard let a = e["ending"]["start"].double, let b = e["ending"]["stop"].double, b > a else { return nil }
                return (a, b)
            }()
            if op != nil || ed != nil {
                map[ord] = (op, ed, dur)
            }
        }
        if map.isEmpty {
            anilibriaMiss.insert(anime.slug)
        } else {
            anilibriaEpisodes[anime.slug] = map
        }
    }

    // MARK: - 3. Anime-Skip GraphQL

    private func fetchAnimeSkip(anime: Anime, epNum: Int, duration: Double, introEnd: Double?) async -> [SkipSegment] {
        if animeSkipEpisodes[anime.slug] == nil && !animeSkipMiss.contains(anime.slug) {
            await loadAnimeSkipShow(anime: anime)
        }
        guard let list = animeSkipEpisodes[anime.slug]?[epNum], !list.isEmpty else { return [] }
        let offset = (introEnd ?? 0) > 0.5 && (introEnd ?? 0) <= 45 ? (introEnd ?? 0) : 0
        let adjusted = list.compactMap { s -> SkipSegment? in
            let from = max(0, s.from + offset)
            let to = duration > 0 ? min(duration, s.to + offset) : (s.to + offset)
            return to > from + 5 ? SkipSegment(kind: s.kind, from: from, to: to, hint: true, source: "Anime-Skip") : nil
        }
        if !adjusted.isEmpty {
            log("Anime-Skip: серия \(epNum) → \(SkipDetector.describe(adjusted))")
        }
        return adjusted
    }

    private func loadAnimeSkipShow(anime: Anime) async {
        let before = unanswered
        let queries = [anime.engName, anime.name, Self.slugTitle(anime.slug)]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var showId: String?
        for q in queries {
            let searchQ = "query($s:String!){searchShows(search:$s){id name}}"
            guard let json = await postAnimeSkip(query: searchQ, variables: ["s": q]) else { continue }
            let shows = json["data"]["searchShows"].array
            if let first = shows.first, let id = first["id"].string {
                showId = id
                break
            }
        }
        guard let showId else {
            if unanswered == before { animeSkipMiss.insert(anime.slug) }
            return
        }
        let epQ = "query($id:ID!){findEpisodesByShowId(showId:$id){number timestamps{at type{name}}}}"
        guard let json = await postAnimeSkip(query: epQ, variables: ["id": showId]) else {
            if unanswered == before { animeSkipMiss.insert(anime.slug) }
            return
        }
        var map: [Int: [SkipSegment]] = [:]
        for ep in json["data"]["findEpisodesByShowId"].array {
            guard let numStr = ep["number"].string, let num = Self.episodeNumber(numStr) else { continue }
            let ts = ep["timestamps"].array.compactMap { item -> (at: Double, name: String)? in
                guard let at = item["at"].double, let name = item["type"]["name"].string else { return nil }
                return (at, name)
            }.sorted { $0.at < $1.at }
            guard !ts.isEmpty else { continue }
            var segs: [SkipSegment] = []
            for i in 0..<ts.count {
                let cur = ts[i]
                let nextAt = i + 1 < ts.count ? ts[i + 1].at : (cur.at + 90)
                guard nextAt > cur.at + 5 else { continue }
                let lower = cur.name.lowercased()
                let kind: SkipSegment.Kind?
                if lower.contains("intro") {
                    kind = .opening
                } else if lower.contains("credits") || lower.contains("outro") {
                    kind = .ending
                } else if lower.contains("recap") {
                    kind = .recap
                } else {
                    kind = nil
                }
                if let kind {
                    segs.append(SkipSegment(kind: kind, from: cur.at, to: nextAt, hint: true))
                }
            }
            if !segs.isEmpty { map[num] = SkipDetector.merge(segs) }
        }
        if map.isEmpty {
            animeSkipMiss.insert(anime.slug)
        } else {
            animeSkipEpisodes[anime.slug] = map
        }
    }

    private func postAnimeSkip(query: String, variables: [String: Any]) async -> JSON? {
        let body: [String: Any] = ["query": query, "variables": variables]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: URL(string: "https://api.anime-skip.com/graphql")!, timeoutInterval: 6)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("th2oogUKrgOf1J8wMSIUPV0IpBMsLOZL", forHTTPHeaderField: "X-Client-ID")
        req.setValue("AnimeLibApp/1.8", forHTTPHeaderField: "User-Agent")
        req.httpBody = payload
        guard let (data, resp) = await ask(req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return try? JSON.parse(data)
    }

    // MARK: - MAL id resolution

    /// Found on another device.
    func take(_ ids: [String: Int]) {
        malCache.merge(ids) { $1 }
        SkipDetector.saveJSON(malCache, "malids.json")
    }

    private func resolveMalId(anime: Anime) async -> Int? {
        if let cached = malCache[anime.slug] {
            return cached > 0 ? cached : nil
        }
        if missMal.contains(anime.slug) { return nil }
        let before = unanswered

        for query in Self.titleCandidates(anime) {
            if let id = await queryAniList(search: query) {
                malCache[anime.slug] = id
                SkipDetector.saveJSON(malCache, "malids.json")
                await SyncItems.shared.changed(.skips)
                log("AniSkip: MAL id \(id) для «\(query)»")
                return id
            }
        }
        if unanswered == before { missMal.insert(anime.slug) }
        return nil
    }

    private func queryAniList(search: String) async -> Int? {
        let query = """
        query ($search: String) {
          Media(search: $search, type: ANIME) {
            idMal
          }
        }
        """
        let body: [String: Any] = ["query": query, "variables": ["search": search]]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: URL(string: "https://graphql.anilist.co")!, timeoutInterval: 6)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("AnimeLibApp/1.8", forHTTPHeaderField: "User-Agent")
        req.httpBody = payload

        guard let (data, resp) = await ask(req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSON.parse(data) else {
            return nil
        }
        return json["data"]["Media"]["idMal"].int
    }

    // MARK: - Helpers

    private static func computeOffset(duration: Double, origLength: Double?, introEnd: Double?) -> Double {
        if let introEnd, introEnd > 0.5, introEnd <= 45 {
            return introEnd
        }
        if let origLength, origLength > 60, duration > 60 {
            let delta = duration - origLength
            if delta > 0.5 && delta <= 45 {
                return delta
            }
        }
        return 0
    }

    private static func titleCandidates(_ anime: Anime) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in [anime.name, anime.engName, anime.rusName, slugTitle(anime.slug)] {
            guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { continue }
            if seen.insert(s.lowercased()).inserted { out.append(s) }
        }
        return out
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func episodeNumber(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = Int(trimmed), exact > 0 { return exact }
        let digits = trimmed.prefix { $0.isNumber }
        if let n = Int(digits), n > 0 { return n }
        return nil
    }

    private static func slugTitle(_ slug: String) -> String {
        var s = slug
        if let range = s.range(of: "--") {
            s = String(s[range.upperBound...])
        }
        if s.hasSuffix("-anime") {
            s = String(s.dropLast(6))
        }
        return s.replacingOccurrences(of: "-", with: " ")
    }
}
