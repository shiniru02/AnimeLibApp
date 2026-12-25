import CryptoKit
import Foundation

/// The site's last answers about lists and titles, on the phone: a page
/// opens on what it showed last time while the site is asked anew. Never
/// given out as a new answer: only what asks inside `API.kept { }` gets them.
final class KeptAnswers: @unchecked Sendable {
    static let limit = 400
    private let folder: URL
    private let queue = DispatchQueue(label: "kept-answers", qos: .utility)

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        queue.async { self.prune() }
    }

    /// First pages of lists, titles and episode lists; not searches.
    static func keeps(_ path: String, _ query: [(String, String)]) -> Bool {
        guard !query.contains(where: { $0.0 == "q" }),
              query.first(where: { $0.0 == "page" }).map({ $0.1 == "1" }) ?? true else { return false }
        let parts = path.split(separator: "/")
        switch parts.first {
        case "anime": return parts.count <= 2
        case "episodes", "bookmarks": return parts.count == 1 || parts.dropFirst().first == "folder" && parts.count == 3
        case "collections": return parts.count == 2
        default: return false
        }
    }

    private func file(_ key: String) -> URL {
        folder.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    func get(_ key: String, maxAge: Double? = nil) -> Data? {
        queue.sync {
            let f = file(key)
            if let maxAge {
                guard let at = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date,
                      Date().timeIntervalSince(at) < maxAge else { return nil }
            }
            return try? Data(contentsOf: f)
        }
    }

    func set(_ key: String, _ data: Data) {
        queue.async { try? data.write(to: self.file(key), options: .atomic) }
    }

    /// Signed out: the lists were the account's.
    func clear() {
        queue.async {
            for f in self.files() { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func files() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    }

    /// The oldest go.
    private func prune() {
        let all = files()
        guard all.count > Self.limit else { return }
        let dated = all.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
        for (f, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(Self.limit) { try? FileManager.default.removeItem(at: f) }
    }
}

/// A title's other names and Shikimori id, kept on the phone: they hardly
/// ever change, and were asked again at every launch.
final class TitleNames: @unchecked Sendable {
    static let shared = TitleNames(file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(API.fixtures ? "titleNames-tests.json" : "titleNames.json"))

    private struct Item: Codable {
        var names: [String]
        var shikimoriId: String?
        var at: Date
    }
    private let file: URL
    private let lock = NSLock()
    private var items: [String: Item]
    private let queue = DispatchQueue(label: "title-names", qos: .utility)

    init(file: URL) {
        self.file = file
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        items = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Item].self, from: $0) } ?? [:]
    }

    /// With no Shikimori id yet it may appear: asked again the next day.
    func get(_ slug: String, now: Date = Date()) -> KikuTitleMeta? {
        lock.withLock {
            guard let i = items[slug], now.timeIntervalSince(i.at) < (i.shikimoriId == nil ? 1 : 30) * 86_400 else { return nil }
            return KikuTitleMeta(otherNames: i.names, shikimoriId: i.shikimoriId)
        }
    }

    func set(_ slug: String, _ m: KikuTitleMeta) {
        lock.lock()
        items[slug] = Item(names: m.otherNames, shikimoriId: m.shikimoriId, at: Date())
        if items.count > 1000, let old = items.min(by: { $0.value.at < $1.value.at })?.key { items[old] = nil }
        let all = items
        lock.unlock()
        queue.async { try? JSONEncoder().encode(all).write(to: self.file, options: .atomic) }
    }
}

/// When the next episodes come, asked of Kiku once a day.
actor AirDays {
    static let shared = AirDays(file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("airDays.json"))

    struct Day: Codable, Equatable {
        var at: Date?
        var number: Int?
        var asked: Date
    }
    private let file: URL
    private var days: [String: Day]

    init(file: URL) {
        self.file = file
        days = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Day].self, from: $0) } ?? [:]
    }

    /// A day has passed, or the episode has come out since.
    static func isDue(_ d: Day?, now: Date = Date()) -> Bool {
        guard let d else { return true }
        return now.timeIntervalSince(d.asked) > 86_400 || d.at.map { $0 <= now && d.asked < $0 } ?? false
    }

    /// `ask` throws when nobody answered: that isn't kept.
    func get(_ slug: String, anew: Bool = false, ask: @Sendable () async throws -> (at: Date, number: Int?)?) async -> (at: Date, number: Int?)? {
        if anew || Self.isDue(days[slug]) {
            do {
                let n = try await ask()
                days[slug] = Day(at: n?.at, number: n?.number, asked: Date())
                days = days.filter { Date().timeIntervalSince($0.value.asked) < 30 * 86_400 }
                try? JSONEncoder().encode(days).write(to: file, options: .atomic)
            } catch {}
        }
        return days[slug].flatMap { d in d.at.map { ($0, d.number) } }
    }
}
