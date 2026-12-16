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
}
