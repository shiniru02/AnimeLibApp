import Foundation
import Observation

/// Marks the user set by hand in the player («Исправить»): exact for that
/// episode and dub, over anything found. Kept in their own file, the same on
/// every device (synced with the skips) and shared from Settings as one
/// file, so the search can be fixed by them.
@MainActor @Observable
final class SkipFixes {
    static let shared = SkipFixes()

    struct Fix: Codable, Equatable {
        var date: Date
        var build: String
        var title: String
        var slug: String
        var episode: String
        var episodeId: Int
        var dub: String
        /// `SkipDetector.teamKey`: AnimeLib's and Kodik's files apart.
        var team: String
        var kind: SkipSegment.Kind
        /// Nil: there is no such part in this episode.
        var from: Double?
        var to: Double?
        /// What the app had for this part before, to see what went wrong.
        var found: [SkipSegment]
        var log: [String]
    }

    /// By `key(episode:team:kind:)`.
    private(set) var fixes: [String: Fix] = [:]
    @ObservationIgnored private let file: URL

    init(file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("skip-fixes.json")) {
        self.file = file
        fixes = (try? JSONDecoder.fixes.decode([String: Fix].self, from: Data(contentsOf: file))) ?? [:]
    }

    var count: Int { fixes.count }

    nonisolated static func key(episode: Int, team: String, kind: SkipSegment.Kind) -> String {
        "\(episode)-\(team)-\(kind.rawValue)"
    }

    /// The parts the user set in this episode and dub.
    func fixes(episode: Int, team: String) -> [Fix] {
        let head = "\(episode)-\(team)-"
        return fixes.filter { $0.key.hasPrefix(head) }.map(\.value)
    }

    /// What the player shows and skips: the user's parts in place of what
    /// was found for them, a part the user removed left out.
    func applied(_ found: [SkipSegment], episode: Int, team: String) -> [SkipSegment] {
        guard !fixes.isEmpty else { return found }
        let own = fixes(episode: episode, team: team)
        guard !own.isEmpty else { return found }
        let kinds = Set(own.map(\.kind))
        let set = own.compactMap { f -> SkipSegment? in
            guard let from = f.from, let to = f.to, to > from else { return nil }
            return SkipSegment(kind: f.kind, from: from, to: to, source: Self.source)
        }
        // A part found where the user put another one is the same part.
        let rest = found.filter { s in
            !kinds.contains(s.kind) && !set.contains { min($0.to, s.to) - max($0.from, s.from) > 5 }
        }
        return (rest + set).sorted { $0.from < $1.from }
    }

    nonisolated static let source = "Вы"

    func set(_ f: Fix) {
        fixes[Self.key(episode: f.episodeId, team: f.team, kind: f.kind)] = f
        save()
        Task { await SyncItems.shared.changed(.skips) }
        let what = f.from.map { "\(Timecode.display($0))–\(Timecode.display(f.to ?? $0))" } ?? "нет"
        log("Пропуски: исправлено вручную — \(f.kind.rawValue) \(what), серия \(f.episode), \(f.dub), всего \(fixes.count)")
    }

    /// From another device: its fixes join these, the later one of a part wins.
    func take(_ items: [String: Fix?]) {
        var changed = false
        for (k, f) in items {
            if let f {
                if fixes[k].map({ $0.date < f.date }) ?? true { fixes[k] = f; changed = true }
            } else if fixes[k] != nil {
                fixes[k] = nil
                changed = true
            }
        }
        if changed { save() }
    }

    /// As synced items: «fix:» and the key.
    func items() -> [String: String] {
        var out: [String: String] = [:]
        for (k, f) in fixes {
            if let data = try? JSONEncoder.fixes.encode(f) { out["fix:" + k] = String(decoding: data, as: UTF8.self) }
        }
        return out
    }

    nonisolated static func decode(_ json: String?) -> Fix? {
        json.flatMap { try? JSONDecoder.fixes.decode(Fix.self, from: Data($0.utf8)) }
    }

    /// One file with the fixes and the marks pressed as wrong before, named
    /// so it is clear in a chat what it is.
    func exportFile(wrong: [SkipReports.Report]) -> URL? {
        struct Export: Encodable {
            let fixes: [Fix]
            let wrong: [SkipReports.Report]
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("AnimeLib-пропуски.json")
        let list = fixes.values.sorted { $0.date < $1.date }
        guard let data = try? JSONEncoder.fixes.encode(Export(fixes: list, wrong: wrong)),
              (try? data.write(to: url)) != nil else { return nil }
        return url
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder.fixes.encode(fixes).write(to: file, options: .atomic)
    }
}

extension JSONEncoder {
    static var fixes: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var fixes: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
