import Foundation

/// Which episodes are out in the starred dub, for the mark on the title
/// page's rows. An episode that is out stays out, so that is kept between
/// launches; «not yet» is asked again each time the page is loaded.
@MainActor
final class DubsOut {
    static let shared = DubsOut()

    private var out: [Int: Set<Int>]
    private let file: URL

    init(file: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dubsOut.json")) {
        self.file = file
        out = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Int: Set<Int>].self, from: $0) } ?? [:]
    }

    func known(_ episode: Int, team: Int) -> Bool { out[team]?.contains(episode) ?? false }

    /// nil: the site didn't say. Yields to what the screens wait for.
    func isOut(_ episode: Int, team: Int) async -> Bool? {
        if known(episode, team: team) { return true }
        guard let r = try? await SitePriority.background({ try await API.shared.episode(episode) }) else { return nil }
        return take(r.translations, episode: episode, team: team)
    }

    func take(_ list: [Translation], episode: Int, team: Int) -> Bool {
        guard list.contains(where: { $0.teamId == team && $0.isSupported }) else { return false }
        if out[team, default: []].insert(episode).inserted, let data = try? JSONEncoder().encode(out) {
            try? data.write(to: file, options: .atomic)
        }
        return true
    }
}
