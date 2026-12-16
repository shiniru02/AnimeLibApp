import Foundation
import NaturalLanguage
import SwiftUI
import Translation

/// Episode names in another language, put into the system's language with
/// Apple's own translator, on the device. A name shows as it came until its
/// translation is ready; translations are kept on disk.
@MainActor
@Observable
final class NameTranslator {
    static let shared = NameTranslator()
    static let key = "translateEpisodeNames"

    /// Off by default; the switch is in Settings.
    var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.key) }
    }
    private(set) var done: [String: String]
    /// Drives `.translationTask` at the app's root: one source language at a time.
    var config: TranslationSession.Configuration?

    @ObservationIgnored private var pending: [String: Set<String>] = [:]
    @ObservationIgnored private var asked = Set<String>()
    @ObservationIgnored private var running: String?
    /// Languages that failed once (no pack, the download was declined, no
    /// translator at all): not asked again until the app restarts, so the
    /// system's sheet doesn't come back over and over.
    @ObservationIgnored private var failed = Set<String>()

    /// Only names in these languages are translated: a short Russian name is
    /// easily taken for Ukrainian or Bulgarian, and must be left alone.
    private static let sources: Set<String> = ["en", "ja", "zh", "ko", "fr", "de", "es", "it", "pt"]

    private let target: Locale.Language
    private var targetCode: String { target.languageCode?.identifier ?? "ru" }

    private var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("episode-names-\(targetCode).json")
    }

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.key) as? Bool ?? false
        target = Locale.Language(identifier: Locale.preferredLanguages.first ?? "ru")
        done = [:]
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            done = saved
        }
    }

    /// The name to show: translated when it is ready, as it came until then.
    func show(_ text: String) -> String {
        guard enabled else { return text }
        if let t = done[text] { return t }
        if asked.insert(text).inserted {
            Task { self.enqueue(text) }
        }
        return text
    }

    private func enqueue(_ text: String) {
        #if targetEnvironment(simulator)
        return  // Apple's translator doesn't run in the simulator.
        #else
        guard text.count >= 3, let code = Self.language(of: text), code != targetCode,
              Self.sources.contains(code), !failed.contains(code) else { return }
        pending[code, default: []].insert(text)
        startNext()
        #endif
    }

    /// The language of a short name, only when the guess is a sure one: a
    /// Japanese name in Latin letters is better left alone than "translated".
    private static func language(of text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.processString(text)
        guard let (lang, p) = r.languageHypotheses(withMaximum: 1).first, p >= 0.6 else { return nil }
        return Locale.Language(identifier: lang.rawValue).languageCode?.identifier
    }

    private func startNext() {
        guard running == nil, let code = pending.first(where: { !$0.value.isEmpty })?.key else { return }
        running = code
        let source = Locale.Language(identifier: code)
        if config?.source == source {
            config?.invalidate()
        } else {
            config = TranslationSession.Configuration(source: source, target: target)
        }
    }

    /// Called by `.translationTask` with a session for `config`.
    func run(_ session: TranslationSession) async {
        guard let code = running else { return }
        let texts = Array(pending.removeValue(forKey: code) ?? [])
        if !texts.isEmpty {
            do {
                let answers = try await session.translations(from: texts.map { TranslationSession.Request(sourceText: $0) })
                for a in answers where !a.targetText.isEmpty { done[a.sourceText] = a.targetText }
                if let data = try? JSONEncoder().encode(done) { try? data.write(to: file, options: .atomic) }
                log("Перевод названий серий (\(code) → \(targetCode)): \(answers.count)")
            } catch {
                failed.insert(code)
                pending[code] = nil
                log("Перевод названий серий (\(code)) не вышел, больше не пробую: \(error.localizedDescription)")
            }
        }
        running = nil
        startNext()
    }
}

/// Hosts the translator's session; put once at the app's root.
struct NameTranslationHost: ViewModifier {
    @State private var translator = NameTranslator.shared

    func body(content: Content) -> some View {
        content.translationTask(translator.config) { session in
            await translator.run(session)
        }
    }
}

extension Episode {
    /// The name as shown: AnimeLib's own, else Kiku's, in the system's
    /// language when it can be.
    @MainActor func shownName(in slug: String) -> String? {
        let own = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = own?.isEmpty == false ? own : EpisodeNames.shared.name(slug, number)?.text
        return raw.map { NameTranslator.shared.show($0) }
    }

    @MainActor func shownLabel(in slug: String) -> String {
        shownName(in: slug).map { "\(title) · \($0)" } ?? title
    }
}
