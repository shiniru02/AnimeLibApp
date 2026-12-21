import Foundation
import SwiftUI

/// Which episodes are filler, from animefillerlist.com (MAL's flags through
/// Jikan don't come through here and are marked less fully). The title is
/// found by its English or original name; the lists are kept on disk, so
/// downloads show them without a network.
@MainActor
@Observable
final class Fillers {
    static let shared = Fillers()

    private struct Saved: Codable {
        /// AnimeLib slug → filler episode numbers.
        var byAnime: [String: [Int]] = [:]
        var at: [String: Date] = [:]
        /// animefillerlist's own list of shows: normalised name → its slug.
        var shows: [String: String] = [:]
        var showsAt: Date?
    }

    private(set) var byAnime: [String: Set<Int>] = [:]
    @ObservationIgnored private var saved = Saved()
    @ObservationIgnored private var loading = Set<String>()

    private static let base = "https://www.animefillerlist.com"

    private var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("fillers.json")
    }

    private init() {
        if API.fixtures {
            // The test title: its second episode is filler.
            byAnime = ["fixture": [2]]
            return
        }
        if let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = s
            byAnime = s.byAnime.mapValues(Set.init)
        }
    }

    func isFiller(_ ep: Episode, slug: String) -> Bool {
        guard let set = byAnime[API.fixtures ? "fixture" : slug], let n = Int(ep.number) else { return false }
        return set.contains(n)
    }

    /// Looks the title up once a week; on a failure what was saved stays.
    func load(_ anime: Anime) async {
        guard !API.fixtures else { return }
        if let t = saved.at[anime.slug], Date().timeIntervalSince(t) < 7 * 86400 { return }
        guard loading.insert(anime.slug).inserted else { return }
        defer { loading.remove(anime.slug) }
        guard let shows = await showList() else { return }
        let names = [anime.engName, anime.name, anime.rusName].compactMap { $0 }.map(Self.norm)
        guard let show = names.lazy.compactMap({ shows[$0] }).first else {
            remember(anime.slug, [])
            return
        }
        guard let html = await fetch("/shows/\(show)") else { return }
        let numbers = Self.fillers(in: html)
        remember(anime.slug, numbers)
        log("Филлеры \(anime.slug) (\(show)): \(numbers.count)")
    }

    private func remember(_ slug: String, _ numbers: [Int]) {
        byAnime[slug] = numbers.isEmpty ? nil : Set(numbers)
        saved.byAnime[slug] = numbers.isEmpty ? nil : numbers
        saved.at[slug] = Date()
        save()
    }

    private func showList() async -> [String: String]? {
        if let t = saved.showsAt, Date().timeIntervalSince(t) < 7 * 86400, !saved.shows.isEmpty { return saved.shows }
        guard let html = await fetch("/shows") else { return saved.shows.isEmpty ? nil : saved.shows }
        let shows = Self.shows(in: html)
        guard !shows.isEmpty else { return saved.shows.isEmpty ? nil : saved.shows }
        saved.shows = shows
        saved.showsAt = Date()
        save()
        return shows
    }

    private func fetch(_ path: String) async -> String? {
        guard let url = URL(string: Self.base + path) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return String(decoding: data, as: UTF8.self)
        } catch {
            log("Филлеры не загрузились: \(error.localizedDescription)")
            return nil
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
    }

    // MARK: Reading the pages

    nonisolated static func norm(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// «Name (Other name)» → both names. A few entries carry another show's
    /// name: one of the names must hold the slug's first word.
    nonisolated static func shows(in html: String) -> [String: String] {
        var out: [String: String] = [:]
        let re = try! NSRegularExpression(pattern: #"<a href="/shows/([a-z0-9-]+)">([^<]+)</a>"#)
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let slug = ns.substring(with: m.range(at: 1))
            let title = ns.substring(with: m.range(at: 2))
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#039;", with: "'")
            var names = [title]
            if let open = title.firstIndex(of: "("), let close = title.lastIndex(of: ")"), open < close {
                names = [String(title[..<open]), String(title[title.index(after: open)..<close])]
            }
            let first = norm(slug.split(separator: "-").first.map(String.init) ?? "")
            let normed = names.map(norm).filter { !$0.isEmpty }
            guard normed.contains(where: { $0.contains(first) }) else { continue }
            // Two shows may share a name («One Pace» is listed as One Piece):
            // the one whose address is that name wins.
            for n in normed where out[n] == nil || norm(slug) == n { out[n] = slug }
        }
        return out
    }

    /// The numbers of the rows marked «filler» (not the mixed ones).
    nonisolated static func fillers(in html: String) -> [Int] {
        let re = try! NSRegularExpression(pattern: #"<tr class="filler[^"]*"[^>]*>\s*<td class="Number">(\d+)</td>"#)
        let ns = html as NSString
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length))
            .compactMap { Int(ns.substring(with: $0.range(at: 1))) }
    }
}

/// The small grey mark beside a filler episode's number.
struct FillerBadge: View {
    var body: some View {
        Badge(text: "ФИЛЛЕР", color: Color(uiColor: .systemGray))
            .accessibilityIdentifier("episode.filler")
    }
}
