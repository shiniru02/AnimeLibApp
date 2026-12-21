import Foundation

struct Anime: Identifiable, Hashable, Codable {
    let id: Int
    let slug: String
    let name: String
    let rusName: String?
    let engName: String?
    let cover: URL?
    let thumb: URL?
    let rating: String?
    let year: String?
    let type: String?
    let status: String?
    let ageRestriction: String?
    /// The same title on AniList: where it was made, wide pictures.
    var anilistId: Int? = nil

    var title: String { rusName ?? name }
    var subtitle: String? {
        let other = engName ?? (rusName != nil ? name : nil)
        return other == title ? nil : other
    }

    init?(_ j: JSON) {
        guard let slug = j["slug_url"].string ?? j["slug"].string else { return nil }
        id = j["id"].int ?? 0
        self.slug = slug
        name = j["name"].string ?? slug
        rusName = j["rus_name"].string
        engName = j["eng_name"].string
        let c = j["cover"]
        cover = URL.lib(c["default"].string ?? c["md"].string ?? c["thumbnail"].string)
        thumb = URL.lib(c["thumbnail"].string ?? c["md"].string ?? c["default"].string)
        rating = j["rating"]["averageFormated"].string ?? j["rating"]["average"].string
        year = j["releaseDateString"].string ?? j["releaseDate"].string.map { String($0.prefix(4)) }
        type = j["type"]["label"].string
        status = j["status"]["label"].string
        ageRestriction = j["ageRestriction"]["label"].string
        anilistId = j["anilist_id"].int
    }

    init(slug: String, title: String, cover: URL?, year: String? = nil, type: String? = nil, status: String? = nil) {
        id = 0
        self.slug = slug
        name = title
        rusName = title
        engName = nil
        self.cover = cover
        thumb = cover
        rating = nil
        self.year = year
        self.type = type
        self.status = status
        ageRestriction = nil
    }

    static func == (a: Anime, b: Anime) -> Bool { a.slug == b.slug }
    func hash(into h: inout Hasher) { h.combine(slug) }
}

/// A collection (подборка) from the site.
struct FeedCollection: Identifiable, Hashable, Codable {
    let id: Int
    let name: String
    let count: Int?
    /// A few covers of titles in it, for the card.
    let covers: [URL]

    init?(_ j: JSON) {
        guard let id = j["id"].int,
              let name = j["name"].string ?? j["title"].string else { return nil }
        self.id = id
        self.name = name
        count = j["items_count"].int ?? j["count"].int ?? j["titles_count"].int
        let previewCovers = j["previews"].array.prefix(3).compactMap {
            URL.lib($0["default"].string ?? $0["md"].string ?? $0["thumbnail"].string)
        }
        covers = previewCovers.isEmpty
            ? JSON.findAnime(j, limit: 3).compactMap { $0.cover ?? $0.thumb }
            : previewCovers
    }
}

struct AnimeDetails {
    let anime: Anime
    let summary: String
    let genres: [String]
    let background: URL?
    let otherNames: [String]
    let shikimoriId: String?
    /// How many episodes there will be, when the site knows («11 из 26»).
    let plannedEpisodes: Int?

    init?(_ j: JSON) {
        guard let anime = Anime(j) else { return nil }
        self.anime = anime
        plannedEpisodes = j["items_count"]["total"].int.flatMap { $0 > 0 ? $0 : nil }
        summary = Self.text(j["summary"])
        genres = (j["genres"].array + j["tags"].array).compactMap { $0["name"].string }
        // Titles without one get the site's grey placeholder: none, then.
        background = j["background"]["filename"].string == nil ? nil : URL.lib(j["background"]["url"].string)
        otherNames = j["otherNames"].array.compactMap { $0.string }
        shikimoriId = Self.extractShikimoriId(j["shikimori_href"].string)
    }

    static func extractShikimoriId(_ href: String?) -> String? {
        guard let href, !href.isEmpty else { return nil }
        if let range = href.range(of: #"/animes/[a-zA-Z]*(\d+)"#, options: .regularExpression) {
            let match = String(href[range])
            let digits = match.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            if !digits.isEmpty { return digits }
        }
        if let range = href.range(of: #"\d+"#, options: .regularExpression) {
            return String(href[range])
        }
        return nil
    }

    /// The description is plain text or a ProseMirror document.
    static func text(_ j: JSON) -> String {
        if let s = j.string { return s }
        var paragraphs: [String] = []
        func walk(_ node: JSON, _ out: inout String) {
            if case .array(let a) = node { a.forEach { walk($0, &out) }; return }
            // Only objects have children; anything else ends the walk.
            guard node.isObject else { return }
            switch node["type"].string {
            // Raw: «Продолжение » followed by an italic piece needs its space.
            case "text": out += node["text"].rawString ?? ""
            case "hardBreak": out += "\n"
            default: break
            }
            walk(node["content"], &out)
        }
        for block in j["content"].array {
            var s = ""
            walk(block, &s)
            let line = s.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { paragraphs.append(line) }
        }
        return paragraphs.joined(separator: "\n")
    }
}

struct Episode: Identifiable, Hashable, Codable {
    let id: Int
    let name: String?
    let number: String
    let season: String
    let itemNumber: Int

    init?(_ j: JSON, index: Int) {
        guard let id = j["id"].int else { return nil }
        self.id = id
        name = j["name"].string
        number = j["number"].string ?? String(index + 1)
        season = j["season"].string ?? "1"
        itemNumber = j["item_number"].int ?? index + 1
    }

    var title: String { "Серия \(number)" }
    var label: String { name.map { "\(title) · \($0)" } ?? title }
}

struct VideoServer: Hashable {
    let id: String
    let url: String
}

/// One way to watch an episode: a team's voice-over or subtitles in the AnimeLib
/// player (mp4 files) or in Kodik (a web player).
struct Translation: Identifiable, Hashable, Codable {
    struct Quality: Hashable, Codable {
        let href: String
        let quality: Int
    }
    struct Subtitle: Hashable, Codable {
        let format: String
        let src: String
    }
    struct Timecode: Hashable, Codable {
        let type: String
        let from: Double
        let to: Double
    }

    let id: Int
    let player: String
    let teamId: Int?
    let team: String
    let typeId: Int?
    let typeLabel: String
    let src: String?
    let videoDomain: String?
    let qualities: [Quality]
    let subtitles: [Subtitle]
    let timecodes: [Timecode]
    let views: Int

    init?(_ j: JSON) {
        guard let id = j["id"].int else { return nil }
        self.id = id
        player = j["player"].string ?? ""
        teamId = j["team"]["id"].int
        team = j["team"]["name"].string ?? "Без названия"
        typeId = j["translation_type"]["id"].int
        typeLabel = j["translation_type"]["label"].string ?? ""
        src = j["src"].string
        videoDomain = j["video_domain"].string
        qualities = j["video"]["quality"].array.compactMap { q in
            guard let href = q["href"].string, let quality = q["quality"].int else { return nil }
            return Quality(href: href, quality: quality)
        }.sorted { $0.quality > $1.quality }
        subtitles = j["subtitles"].array.compactMap { s in
            guard let src = s["src"].string ?? s["url"].string else { return nil }
            return Subtitle(format: (s["format"].string ?? "vtt").lowercased(), src: src)
        }
        timecodes = j["timecode"].array.compactMap { t in
            guard let type = t["type"].string, let from = t["from"].double, let to = t["to"].double else { return nil }
            return Timecode(type: type, from: from, to: to)
        }
        views = j["views"].int ?? 0
    }

    var isNative: Bool { player.lowercased() == "animelib" && !qualities.isEmpty }
    var isKodik: Bool { player.lowercased() == "kodik" && src != nil }
    var isSupported: Bool { isNative || isKodik }
    var isSubs: Bool { typeId == 1 }
    /// The dub's name, saying when it is subtitles: «Shachiburi», «субтитры AniLibria».
    var releaseName: String {
        isSubs && !team.lowercased().contains("субтитр") ? "субтитры \(team)" : team
    }

    var bestQuality: Int { qualities.first?.quality ?? 0 }

    /// Best quality not above `limit` (0 = no limit), else the lowest.
    func pick(_ limit: Int) -> Quality? {
        if limit == 0 { return qualities.first }
        return qualities.first { $0.quality <= limit } ?? qualities.last
    }

    var detail: String {
        var parts = [typeLabel].filter { !$0.isEmpty }
        if isNative {
            parts.append(bestQuality > 0 ? "до \(bestQuality)p" : "AnimeLib")
            if !subtitles.isEmpty { parts.append("субтитры") }
        } else {
            parts.append("Kodik")
        }
        return parts.joined(separator: " · ")
    }

    var opening: Timecode? { timecodes.first { $0.type == "opening" } }
    var ending: Timecode? { timecodes.first { $0.type == "ending" } }
}

struct BookmarkFolder: Identifiable, Hashable {
    let id: Int
    let name: String
    let count: Int?

    static let allId = 0
}

extension URL {
    /// Builds a URL from what the API returns: protocol-relative or with Cyrillic letters.
    static func lib(_ s: String?) -> URL? {
        guard var s, !s.isEmpty else { return nil }
        if s.hasPrefix("//") { s = "https:" + s }
        return URL(string: s.encodedNonASCII)
    }
}

extension String {
    /// Percent-encodes characters URL(string:) rejects (the main video server's
    /// address has a Cyrillic letter in it), keeping existing escapes.
    var encodedNonASCII: String {
        var out = ""
        for scalar in unicodeScalars {
            if scalar.isASCII && scalar != " " {
                out.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            }
        }
        return out
    }
}
