import SwiftUI
import UIKit

/// What the «Пропуски» card and its list say about the marks of an episode.
@MainActor
enum SkipInfo {
    static func status(_ m: PlayerModel) -> String {
        if m.skipStatus == .searching { return Prefs.detectSkips ? "Ищу, по звуку тоже…" : "Ищу в базах…" }
        let failed: Bool = if case .failed = m.skipStatus { true } else { false }
        if m.skips.isEmpty { return failed ? "Поиск не удался" : "Не найдены" }
        if m.skipStatus == .site { return "С AnimeLib" }
        return failed ? "Найдены, звук не прочитался" : "Найдены"
    }

    /// The reason the search found nothing or failed, if there is one.
    static func reason(_ m: PlayerModel) -> String? {
        switch m.skipStatus {
        case .nothing(let r), .failed(let r): return r
        default: return nil
        }
    }

    static func name(_ k: SkipSegment.Kind) -> String {
        switch k {
        case .intro, .outro: return "Заставка"
        case .opening: return "Опенинг"
        case .ending: return "Эндинг"
        case .recap: return "Пересказ"
        }
    }

    static func source(_ s: SkipSegment) -> String { s.source ?? (s.isHint ? "базы" : "звук") }

    /// The same by name, for the card and its list: AnimeLib, Kodik, the base the mark is
    /// from, or the app's own search by the sound. A base's mark checked by
    /// the sound is still that base's.
    static func shortSource(_ s: SkipSegment) -> String {
        let src = source(s)
        if src == "звук" { return "Алгоритм" }
        if src == SkipFixes.source { return "Вы" }
        if src == "сайт" || src.hasPrefix("сайт · ") { return "AnimeLib" }
        if src.hasPrefix("Kodik") { return "Kodik" }
        return ["Anime-Skip", "AniSkip", "AniLibria"].first { src.contains($0) } ?? "База"
    }

    /// Whose dub the mark came from, and its source without the dub's name:
    /// («Ваша озвучка», «Kodik»), («Другая озвучка: AniDub», «сайт»).
    static func origin(_ s: SkipSegment, dub: Translation?) -> (whose: String, from: String) {
        let src = source(s)
        let first = src.components(separatedBy: " и ").first ?? src
        if first.hasPrefix("звук") || first == "сайт" { return ("Ваша озвучка", src) }
        for base in ["Kodik", "сайт"] where first.hasPrefix(base + " · ") {
            let team = String(first.dropFirst(base.count + 3))
            let own = dub.map { team == $0.releaseName || team == $0.team } ?? false
            return (own ? "Ваша озвучка" : "Другая озвучка: \(team)", base + src.dropFirst(first.count))
        }
        // AniLibria's marks are taken for its own release only.
        if first == "AniLibria" { return ("Ваша озвучка", src) }
        return ("Без привязки к озвучке", src)
    }

    static func line(_ s: SkipSegment) -> String {
        "\(name(s.kind)) \(Timecode.display(s.from))–\(Timecode.display(s.to)) · \(shortSource(s))"
    }
}

/// Half a row under the video, beside the seasons: whether the marks are
/// still being looked for and where the ones found came from.
struct SkipsPreview: View {
    let model: PlayerModel
    let open: () -> Void

    private var marks: [SkipSegment] { model.skips.sorted { $0.from < $1.from } }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Пропуски")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if model.skipStatus == .searching {
                        ProgressView().controlSize(.mini)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(SkipInfo.status(model))
                    .font(.footnote)
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                ForEach(Array(marks.prefix(2).enumerated()), id: \.offset) { _, s in
                    Text(SkipInfo.line(s))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .foregroundStyle(.primary)
            .padding(12)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.skips")
    }
}

/// Every mark of the episode: what and when, and «Неправильно» beside it.
/// The state is said only while it is looked for or when nothing is found.
struct SkipsList: View {
    let model: PlayerModel

    /// Whether the state line is there: nothing yet, or a failure. Looked for
    /// again with marks on the list, it is not put above them: the window
    /// would jump; the greyed «Пересчитать» and the card say it.
    static func showsStatus(_ m: PlayerModel) -> Bool {
        if m.skips.isEmpty { return true }
        if case .failed = m.skipStatus { return true }
        return false
    }

    /// «Пересчитать» under the marks: the app's own player only.
    static func recounts(_ m: PlayerModel) -> Bool { m.mode == .native && m.current?.isSupported == true }

    /// The sheet's height: the bar, the state if it is there, a row per mark, the button.
    static func height(_ m: PlayerModel) -> CGFloat {
        CGFloat(70 + (showsStatus(m) ? 110 : 0) + (m.skips.isEmpty ? 0 : 50 + 66 * m.skips.count) + (recounts(m) ? 50 : 0))
    }
    @Environment(\.dismiss) private var dismiss
    /// Set when it is shown in the iPad's column instead of a sheet.
    var onClose: (() -> Void)?

    /// The list goes; the panel to set the part opens under the video.
    private func fix(_ mark: SkipSegment?) {
        model.startFix(mark)
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        NavigationStack {
            List {
                if Self.showsStatus(model) {
                    Section {
                        HStack {
                            Text(SkipInfo.status(model))
                            if model.skipStatus == .searching {
                                Spacer()
                                ProgressView()
                            }
                        }
                    } footer: {
                        if let r = SkipInfo.reason(model) { Text(r) }
                    }
                }
                if !model.skips.isEmpty {
                    Section {
                        ForEach(Array(model.skips.sorted { $0.from < $1.from }.enumerated()), id: \.offset) { _, s in
                            HStack {
                                Circle().fill(PlayerScrubber.color(s.kind)).opacity(s.isHint ? 0.45 : 1)
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(SkipInfo.name(s.kind)) \(Timecode.display(s.from))–\(Timecode.display(s.to))")
                                    Text(SkipInfo.shortSource(s))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .accessibilityIdentifier("skips.source")
                                }
                                Spacer(minLength: 8)
                                Button("Исправить") { fix(s) }
                                    .font(.footnote.weight(.semibold))
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("skips.fix")
                            }
                        }
                    }
                }
                if Self.recounts(model) {
                    Section {
                        HStack(spacing: 10) {
                            Button("Добавить метку") { fix(nil) }
                                .buttonStyle(PrimaryButtonStyle(fill: Color(uiColor: .tertiarySystemFill), text: .primary))
                                .accessibilityIdentifier("skips.add")
                            Button("Пересчитать") { model.recountSkips() }
                                .buttonStyle(PrimaryButtonStyle())
                                .disabled(model.skipStatus == .searching)
                                .accessibilityIdentifier("skips.recount")
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }
            }
            // The marks right under the title, not a screen's height below.
            .contentMargins(.top, 0, for: .scrollContent)
            .listSectionSpacing(.compact)
            .navigationTitle("Пропуски")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { if let onClose { onClose() } else { dismiss() } } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Закрыть")
                        .accessibilityIdentifier("skips.close")
                }
            }
        }
    }
}

/// Settings → «Исправленные пропуски»: the marks set by hand in the player
/// (and the ones pressed as wrong before 2.59.13), to send as one file.
struct SkipReportsView: View {
    @State private var asking = false
    private var reports: SkipReports { .shared }
    private var fixes: SkipFixes { .shared }

    /// The settings row's count.
    @MainActor static var count: Int { SkipFixes.shared.count + SkipReports.shared.count }

    var body: some View {
        List {
            Section {
                if Self.count == 0 {
                    Text("Пока нет")
                        .foregroundStyle(.secondary)
                } else {
                    ShareFileButton(title: "Поделиться файлом") { fixes.exportFile(wrong: reports.reports) }
                }
            } footer: {
                Text("Отправьте файл Claude — он починит поиск пропусков.")
            }
            if fixes.count > 0 {
                Section("\(fixes.count)") {
                    ForEach(fixes.fixes.values.sorted { $0.date > $1.date }, id: \.date) { f in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Серия \(f.episode) · \(f.title)")
                                .lineLimit(1)
                            Text("\(SkipInfo.name(f.kind)) \(f.from.map { "\(Timecode.display($0))–\(Timecode.display(f.to ?? $0))" } ?? "нет") · \(f.dub)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if reports.count > 0 {
                Section {
                    Button("Очистить", role: .destructive) { asking = true }
                }
                Section("Неправильно · \(reports.count)") {
                    ForEach(Array(reports.reports.reversed().enumerated()), id: \.offset) { _, r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Серия \(r.episode) · \(r.title)")
                                .lineLimit(1)
                            Text("\(r.kind) \(Timecode.display(r.from))–\(Timecode.display(r.to)) · \(r.source) · \(r.dub)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Исправленные пропуски")
        .confirmationDialog("Удалить отметки «Неправильно»?", isPresented: $asking, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { reports.clear() }
        }
        .logsScreen("Исправленные пропуски")
    }
}

/// A row that shares a file. On iPad a ShareLink in a list row opened its
/// popover at the top of the screen, squeezed to an empty strip: this one
/// opens it from the row itself.
struct ShareFileButton: View {
    let title: String
    /// Only the arrow, at the end of a row.
    var iconOnly = false
    let file: () -> URL?
    @State private var frame: CGRect = .zero

    var body: some View {
        Button {
            guard let url = file() else { return }
            ShareSheet.open(url, from: frame)
        } label: {
            if iconOnly {
                Image(systemName: "square.and.arrow.up").accessibilityLabel(title)
            } else {
                Label(title, systemImage: "square.and.arrow.up")
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
}

enum ShareSheet {
    /// `frame`: the row it comes from, on the screen (an iPad points at it).
    @MainActor
    static func open(_ url: URL, from frame: CGRect) {
        guard let window = PlayerWindow.keyWindow(), var top = window.rootViewController else { return }
        while let p = top.presentedViewController { top = p }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = window
            pop.sourceRect = frame
            pop.permittedArrowDirections = [.up, .down]
        }
        sheet.completionWithItemsHandler = { kind, done, _, error in
            log("Поделиться: \(kind?.rawValue ?? "закрыто"), \(done ? "готово" : "не отправлено")\(error.map { " — \($0.localizedDescription)" } ?? "")")
        }
        top.present(sheet, animated: true)
        log("Делюсь файлом \(url.lastPathComponent)")
    }
}
