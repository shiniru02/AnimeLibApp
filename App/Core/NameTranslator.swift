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
    /// The switch was turned on and the languages are being got ready
    /// (the system asks to download them): on only when that worked.
    private(set) var preparing = false
    @ObservationIgnored private var toPrepare: [String] = []
    /// Languages names mostly come in.
    private static let mainSources = ["en", "ja"]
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

    /// The switch in Settings: turning it on first gets the languages ready
    /// once (the system's own download sheet); declined, it stays off.
    func setOn(_ on: Bool) {
        guard on else {
            enabled = false
            preparing = false
            toPrepare = []
            return
        }
        #if targetEnvironment(simulator)
        enabled = true  // Apple's translator doesn't run in the simulator.
        #else
        guard !enabled, !preparing else { return }
        preparing = true
        failed = []
        Task {
            var need: [String] = []
            let availability = LanguageAvailability()
            for code in Self.mainSources {
                let status = await availability.status(from: Locale.Language(identifier: code), to: target)
                if status == .supported { need.append(code) }
            }
            toPrepare = need
            log("Перевод названий: нужно скачать \(need.isEmpty ? "ничего" : need.joined(separator: ", "))")
            prepareNext()
        }
        #endif
    }

    private func prepareNext() {
        guard preparing else { return }
        guard let code = toPrepare.first else {
            preparing = false
            enabled = true
            return
        }
        running = "prepare:" + code
        let source = Locale.Language(identifier: code)
        if config?.source == source {
            config?.invalidate()
        } else {
            config = TranslationSession.Configuration(source: source, target: target)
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
        // A word or two in Latin letters is English far more often than
        // German or Dutch («Gangster» was left as it came).
        let latin = text.unicodeScalars.allSatisfy { $0.isASCII }
        if latin { r.languageHints = [.english: 0.7, .german: 0.05, .french: 0.05, .spanish: 0.05] }
        r.processString(text)
        guard let (lang, p) = r.languageHypotheses(withMaximum: 1).first, p >= (latin ? 0.5 : 0.6) else { return nil }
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
        if code.hasPrefix("prepare:") {
            let lang = String(code.dropFirst(8))
            do {
                try await session.prepareTranslation()
                log("Перевод названий: язык \(lang) готов")
                toPrepare.removeAll { $0 == lang }
                running = nil
                prepareNext()
            } catch {
                log("Перевод названий: язык \(lang) не скачан (\(error.localizedDescription)), перевод выключен")
                running = nil
                toPrepare = []
                preparing = false
                enabled = false
            }
            startNext()
            return
        }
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
        let own = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let kiku = EpisodeNames.shared.name(slug, number)
        // Kiku often has the name already in Russian: better than AnimeLib's
        // English or Japanese one, and than a machine translation of it.
        let raw: String?
        if let own, !own.hasCyrillic, let k = kiku, k.text.hasCyrillic {
            raw = k.text
        } else {
            raw = own ?? kiku?.text
        }
        return raw.map { NameTranslator.shared.show($0) }
    }

    @MainActor func shownLabel(in slug: String) -> String {
        shownName(in: slug).map { "\(title) · \($0)" } ?? title
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
    var hasCyrillic: Bool { unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } }
}
