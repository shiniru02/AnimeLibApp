import Foundation

/// Episode names from Kiku for titles AnimeLib has none for: Russian names
/// written by people when there are any, else English or a machine
/// translation. Found by the title's Shikimori id; kept on disk for a day.
@MainActor
@Observable
final class EpisodeNames {
    static let shared = EpisodeNames()

    struct Name: Codable {
        let text: String
        let lang: String
        let machine: Bool
    }

    private struct Entry: Codable {
        let names: [String: Name]
        let at: Date
    }

    /// Per AnimeLib slug: episode number → name.
    private(set) var byAnime: [String: [String: Name]] = [:]
    @ObservationIgnored private var at: [String: Date] = [:]
    @ObservationIgnored private var loading = Set<String>()

    private var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("kiku-episode-names.json")
    }

    private init() {
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            byAnime = saved.mapValues(\.names)
            at = saved.mapValues(\.at)
        }
    }

    func name(_ slug: String, _ number: String) -> Name? { byAnime[slug]?[number] }

    /// Fetches the names once a day; the Shikimori id is looked up when not given.
    func load(slug: String, shikimoriId: String? = nil) async {
        if let t = at[slug], Date().timeIntervalSince(t) < 86400 { return }
        guard loading.insert(slug).inserted else { return }
        defer { loading.remove(slug) }
        var sid = shikimoriId
        if sid == nil { sid = await SitePriority.background { await API.shared.kikuTitleMeta(slug)?.shikimoriId } }
        guard let sid else { return }

        var c = URLComponents(string: Config.kikuAPIBase + "/titles/by-external")!
        c.queryItems = [URLQueryItem(name: "shikimori", value: sid), URLQueryItem(name: "include", value: "episodes")]
        var req = URLRequest(url: c.url!)
        req.setValue(Config.kikuClientId, forHTTPHeaderField: "X-Kiku-Client-Id")
        req.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSON.parse(data) else { return }
        // The list may come at the top or inside the title. With no list at
        // all the server doesn't give names yet: ask again next time.
        let list: [JSON]
        if case .array(let a) = j["episodes"] { list = a }
        else if case .array(let a) = j["title"]["episodes"] { list = a }
        else { return }
        var names: [String: Name] = [:]
        for e in list {
            guard let n = e["number"].int ?? e["number"].string.flatMap(Int.init),
                  let text = e["name"].string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            names[String(n)] = Name(text: text, lang: e["lang"].string ?? "", machine: e["machine"].bool ?? false)
        }
        byAnime[slug] = names
        at[slug] = Date()
        if !names.isEmpty { log("Названия серий из Kiku: \(slug), \(names.count)") }
        var out: [String: Entry] = [:]
        for (k, v) in byAnime { out[k] = Entry(names: v, at: at[k] ?? Date()) }
        if let data = try? JSONEncoder().encode(out) { try? data.write(to: file, options: .atomic) }
    }
}
