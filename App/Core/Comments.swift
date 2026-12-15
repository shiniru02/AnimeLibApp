import Foundation

/// A comment from the site (`/api/comments`), with its replies.
struct Comment: Identifiable, Hashable {
    let id: Int
    let rootId: Int?
    let user: String
    let avatar: URL?
    let text: String
    let date: Date?
    let up: Int
    let down: Int
    var replies: [Comment] = []

    init?(_ j: JSON) {
        guard let id = j["id"].int else { return nil }
        self.id = id
        let root = j["root_id"].int
        rootId = (root == nil || root == id || root == 0) ? nil : root
        let u = j["user"]
        user = u["username"].string ?? "Гость"
        let avatarNode = u["avatar"]
        avatar = URL.lib(avatarNode.isObject ? (avatarNode["url"].string ?? avatarNode["thumb"].string) : avatarNode.string)
        text = Comment.plain(j["comment"])
        if let ts = j["created_at_ts"].double, ts > 0 {
            date = Date(timeIntervalSince1970: ts > 1e12 ? ts / 1000 : ts)
        } else if let s = j["created_at"].string {
            date = ISO8601DateFormatter.lib.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        } else {
            date = nil
        }
        up = j["votes"]["up"].int ?? 0
        down = j["votes"]["down"].int ?? 0
    }

    var score: Int { up - down }

    /// Comments come as HTML or as a ProseMirror document.
    static func plain(_ j: JSON) -> String {
        if j.isObject { return AnimeDetails.text(j) }
        guard var s = j.string else { return "" }
        for tag in ["<br>", "<br/>", "<br />", "</p>", "</div>"] {
            s = s.replacingOccurrences(of: tag, with: "\n", options: .caseInsensitive)
        }
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        while s.contains("\n\n\n") { s = s.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension ISO8601DateFormatter {
    static let lib: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

extension API {
    enum CommentTarget: Hashable {
        case episode(Int)
        case anime(Int)
        var postType: String {
            switch self {
            case .episode: return "episodes"
            case .anime: return "anime"
            }
        }
        var postId: Int {
            switch self {
            case .episode(let id), .anime(let id): return id
            }
        }
    }

    /// One page of root comments with their replies attached.
    func comments(_ target: CommentTarget, page: Int) async throws -> (items: [Comment], hasNext: Bool) {
        let json = try await call("/comments", query: [
            ("post_id", String(target.postId)),
            ("post_type", target.postType),
            ("page", String(page)),
        ])
        let data = json["data"]
        let roots = (data.isObject ? data["root"].array : data.array).compactMap(Comment.init)
        let replies = data.isObject ? data["replies"].array.compactMap(Comment.init) : []
        let items = roots.map { root -> Comment in
            var c = root
            c.replies = replies.filter { $0.rootId == root.id }
                .sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
            return c
        }
        let meta = json["meta"]
        let hasNext = meta["has_next_page"].bool ?? (roots.count >= 20)
        return (items, hasNext)
    }
}
