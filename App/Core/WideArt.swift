import Foundation

/// A wide picture for a title the site has no background for: AniList's
/// banner, else a frame from Shikimori's screenshots.
enum WideArt {
    /// AniList banners for many titles in one request, by MyAnimeList id
    /// (the same as Shikimori's).
    static func banners(malIds ids: [Int]) async -> [Int: URL] {
        guard !ids.isEmpty else { return [:] }
        let query = "query{Page(perPage:50){media(idMal_in:[\(ids.map(String.init).joined(separator: ","))],type:ANIME){idMal bannerImage}}}"
        var r = URLRequest(url: URL(string: "https://graphql.anilist.co")!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query])
        r.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: r),
              let j = try? JSON.parse(data) else { return [:] }
        var out: [Int: URL] = [:]
        for m in j["data"]["Page"]["media"].array {
            if let id = m["idMal"].int, let s = m["bannerImage"].string, let u = URL(string: s) { out[id] = u }
        }
        return out
    }

    /// The first screenshot on Shikimori.
    static func screenshot(shikimoriId: String) async -> URL? {
        var r = URLRequest(url: URL(string: "https://shikimori.io/api/animes/\(shikimoriId)/screenshots")!)
        r.setValue("AnimeLib iOS", forHTTPHeaderField: "User-Agent")
        r.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: r),
              let j = try? JSON.parse(data),
              let path = j.array.first?["original"].string else { return nil }
        return URL(string: path.hasPrefix("http") ? path : "https://shikimori.io" + path)
    }

    /// Where titles were made («JP», «CN», «KR»), by AniList id or by
    /// MyAnimeList id; 50 a request.
    static func countries(anilistIds: [Int] = [], malIds: [Int] = []) async -> (byAnilist: [Int: String], byMal: [Int: String]) {
        var al: [Int: String] = [:], mal: [Int: String] = [:]
        for chunk in stride(from: 0, to: anilistIds.count, by: 50).map({ Array(anilistIds[$0..<min($0 + 50, anilistIds.count)]) }) {
            for m in await ask("id_in:[\(chunk.map(String.init).joined(separator: ","))]") {
                if let id = m["id"].int, let c = m["countryOfOrigin"].string { al[id] = c }
            }
        }
        for chunk in stride(from: 0, to: malIds.count, by: 50).map({ Array(malIds[$0..<min($0 + 50, malIds.count)]) }) {
            for m in await ask("idMal_in:[\(chunk.map(String.init).joined(separator: ","))]") {
                if let id = m["idMal"].int, let c = m["countryOfOrigin"].string { mal[id] = c }
            }
        }
        return (al, mal)
    }

    private static func ask(_ filter: String) async -> [JSON] {
        let query = "query{Page(perPage:50){media(\(filter),type:ANIME){id idMal countryOfOrigin}}}"
        var r = URLRequest(url: URL(string: "https://graphql.anilist.co")!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query])
        r.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: r),
              let j = try? JSON.parse(data) else { return [] }
        return j["data"]["Page"]["media"].array
    }
}

/// Titles made outside Japan (Chinese donghua and the like), remembered
/// between launches so the feed hides them before AniList answers.
enum NotAnime {
    private static let key = "feedNotAnime"
    private static let checkedKey = "feedOriginChecked"

    static var slugs: Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    private static var checked: Set<String> { Set(UserDefaults.standard.stringArray(forKey: checkedKey) ?? []) }

    static func note(_ found: [String: String]) {
        guard !found.isEmpty else { return }
        let foreign = slugs.union(found.filter { $0.value != "JP" }.map(\.key))
        UserDefaults.standard.set(Array(foreign), forKey: key)
        UserDefaults.standard.set(Array(checked.union(found.keys)), forKey: checkedKey)
    }

    /// Asks AniList about the titles not looked up yet; gives the full set.
    static func check(_ list: [Anime], ids: [String: Int]) async -> Set<String> {
        let done = checked
        let id = { (a: Anime) in a.anilistId ?? ids[a.slug] }
        let todo = list.filter { !done.contains($0.slug) && id($0) != nil }
        // Web series with no AniList id on the site, most donghua among them:
        // by the Shikimori id on the title's page.
        let bare = list.filter { !done.contains($0.slug) && id($0) == nil && $0.type == "ONA" }.prefix(6)
        guard !todo.isEmpty || !bare.isEmpty else { return slugs }
        var found: [String: String] = [:]
        if !todo.isEmpty {
            let (byAnilist, _) = await WideArt.countries(anilistIds: todo.compactMap(id))
            for a in todo { if let i = id(a), let c = byAnilist[i] { found[a.slug] = c } }
        }
        var mal: [String: Int] = [:]
        for a in bare {
            if let sid = try? await SitePriority.background({ try await API.shared.details(a.slug).shikimoriId }), let m = Int(sid) { mal[a.slug] = m }
        }
        if !mal.isEmpty {
            let (_, byMal) = await WideArt.countries(malIds: Array(mal.values))
            for (slug, m) in mal { if let c = byMal[m] { found[slug] = c } }
        }
        note(found)
        log("Лента: страна по AniList — \(found.count) из \(todo.count + bare.count), не японских \(found.values.filter { $0 != "JP" }.count)")
        return slugs
    }
}
