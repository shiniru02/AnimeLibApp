import Foundation

/// A franchise in watching order from Kiku (kiku.moe), found by the title's
/// Shikimori id. Kiku knows the order of the whole franchise; AnimeLib only
/// links each title to its neighbours, sometimes wrongly. No sign-in needed:
/// the app's client id is enough.
enum KikuFranchise {
    struct Item {
        let shikimori: String?
        let name: String
        let original: String
        let format: String
        let status: String
        let year: Int?
        let poster: URL?
        let relation: String
        let current: Bool

        init(_ j: JSON) {
            shikimori = j["externalIds"]["shikimori"].string ?? j["externalIds"]["mal"].string
            name = j["name"].string ?? j["nameOriginal"].string ?? ""
            original = j["nameOriginal"].string ?? name
            format = j["format"].string ?? ""
            status = j["status"].string ?? ""
            year = j["year"].int
            poster = j["posterUrl"].string.flatMap(URL.init(string:))
            relation = j["relationLabel"].string ?? ""
            current = j["current"].bool ?? false
        }

        var isSeason: Bool { format == "tv" }

        /// The kind, worded as AnimeLib words it.
        var formatLabel: String {
            switch format {
            case "tv": return "TV Сериал"
            case "movie": return "Фильм"
            case "ova": return "OVA"
            case "ona": return "ONA"
            case "special", "tv_special": return "Спешл"
            case "music": return "Клип"
            default: return ""
            }
        }

        var statusLabel: String? {
            switch status {
            case "finished": return "Завершён"
            case "ongoing": return "Онгоинг"
            case "announced": return "Анонс"
            default: return nil
            }
        }
    }

    struct Answer {
        let watchOrder: [Item]
        let franchise: [Item]
        /// Kiku's description of the title, in Russian.
        let description: String?
    }

    static func related(shikimori: String) async throws -> Answer {
        var c = URLComponents(string: Config.kikuAPIBase + "/titles/by-external")!
        c.queryItems = [URLQueryItem(name: "shikimori", value: shikimori)]
        var req = URLRequest(url: c.url!)
        req.setValue(Config.kikuClientId, forHTTPHeaderField: "X-Kiku-Client-Id")
        req.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw APIError(status: status, message: "Kiku: тайтл не найден") }
        let j = try JSON.parse(data)
        let r = j["related"]
        return Answer(watchOrder: r["watchOrder"].array.map(Item.init),
                      franchise: r["franchise"].array.map(Item.init),
                      description: j["title"]["description"].string)
    }
}
