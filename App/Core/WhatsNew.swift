import Foundation
import Observation

/// After an update, once: what the new version brings, from its notes on
/// GitHub (only the result since the last release).
@MainActor
@Observable
final class WhatsNew {
    static let shared = WhatsNew()

    struct Notes: Identifiable, Equatable {
        let version: String
        let lines: [String]
        var id: String { version }
    }

    /// Shown while not nil.
    var shown: Notes?

    /// Every version, with its notes.
    static let releases = URL(string: "https://github.com/shiniru02/AnimeLibApp/releases")!
    private static let seenKey = "whatsNewSeen"

    /// The points under «Что нового:», without the line about installing.
    nonisolated static func lines(_ body: String) -> [String] {
        let after = body.components(separatedBy: "Что нового:").dropFirst().first ?? body
        var out: [String] = []
        for raw in after.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- ") { out.append(String(line.dropFirst(2))) } else if !out.isEmpty, line.isEmpty { break }
        }
        return out
    }

    /// As the app opens: a version not seen yet, by someone who had the app
    /// before (a new install shows nothing).
    func check() async {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #if DEBUG
        if API.fixtures, !ProcessInfo.processInfo.arguments.contains("-UITestWhatsNew") { return }
        #endif
        let d = UserDefaults.standard
        let current = AppUpdate.current
        let seen = d.string(forKey: Self.seenKey)
        if seen == nil, Store.shared.history.isEmpty { return d.set(current, forKey: Self.seenKey) }
        guard seen.map({ AppUpdate.isNewer(current, than: $0) }) ?? true else { return }
        guard let url = URL(string: "https://api.github.com/repos/shiniru02/AnimeLibApp/releases/tags/v\(current)") else { return }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let body = (try? JSON.parse(data))?["body"].string else { return }
        let lines = Self.lines(body)
        guard !lines.isEmpty else { return d.set(current, forKey: Self.seenKey) }
        shown = Notes(version: current, lines: lines)
    }

    func close() {
        if let shown { UserDefaults.standard.set(shown.version, forKey: Self.seenKey) }
        shown = nil
    }
}
