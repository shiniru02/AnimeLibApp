import Foundation
import Observation

/// Skip marks the user said are wrong, kept in their own file (the log is
/// cleared on every launch) and shared from Settings as one file.
@MainActor @Observable
final class SkipReports {
    static let shared = SkipReports()

    struct Report: Codable, Equatable {
        var key: String
        var date: Date
        var build: String
        var title: String
        var slug: String
        var episode: String
        var episodeId: Int
        var dub: String
        var kind: String
        var source: String
        var whose: String
        var from: Double
        var to: Double
        var watchingAt: Double
        var log: [String]
    }

    private(set) var reports: [Report] = []
    @ObservationIgnored private let file: URL

    init(file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("skip-reports.json")) {
        self.file = file
        reports = (try? JSONDecoder.reports.decode([Report].self, from: Data(contentsOf: file))) ?? []
    }

    var count: Int { reports.count }

    /// One mark of one episode in one dub: pressed twice, written once.
    static func key(slug: String, episodeId: Int, dub: String, mark: SkipSegment) -> String {
        "\(slug)|\(episodeId)|\(dub)|\(mark.kind)|\(Int(mark.from))|\(Int(mark.to))"
    }

    func contains(_ key: String) -> Bool { reports.contains { $0.key == key } }

    func add(_ r: Report) {
        guard !contains(r.key) else { return }
        reports.append(r)
        save()
        log("Пропуски: метка отмечена как неправильная — \(r.kind) \(Timecode.display(r.from))–\(Timecode.display(r.to)), \(r.source), всего \(reports.count)")
    }

    func clear() {
        reports.removeAll()
        save()
    }

    /// A copy to share, named so it is clear in a chat what it is.
    func exportFile() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("AnimeLib-пропуски.json")
        guard let data = try? JSONEncoder.reports.encode(reports), (try? data.write(to: url)) != nil else { return nil }
        return url
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder.reports.encode(reports).write(to: file, options: .atomic)
    }

    /// The skip lines of the log, the latest last.
    static func skipLines(_ lines: [String]) -> [String] {
        let words = ["Пропуск", "метки", "AniSkip", "Anime-Skip", "AniLibria", "опенинг", "эндинг"]
        return Array(lines.filter { l in words.contains { l.contains($0) } }.suffix(40))
    }
}

private extension JSONEncoder {
    static var reports: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

private extension JSONDecoder {
    static var reports: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
