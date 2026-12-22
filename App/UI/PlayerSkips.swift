import SwiftUI

/// What the «Пропуски» card and its list say about the marks of an episode.
@MainActor
enum SkipInfo {
    static func status(_ m: PlayerModel) -> String {
        if m.skipStatus == .searching { return Prefs.detectSkips ? "Ищу, по звуку тоже…" : "Ищу в базах…" }
        if m.mode != .native { return "В плеере Kodik свои" }
        let failed: Bool = if case .failed = m.skipStatus { true } else { false }
        if m.skips.isEmpty { return failed ? "Поиск не удался" : "Не найдены" }
        if m.skipStatus == .site { return "С сайта" }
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
        return ("Без привязки к озвучке", src)
    }

    static func line(_ s: SkipSegment) -> String {
        "\(name(s.kind)) \(Timecode.display(s.from))–\(Timecode.display(s.to)) · \(source(s))"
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

/// Every mark of the episode: when, from where, and whether it is skipped
/// by itself or offered by a button.
struct SkipsList: View {
    let model: PlayerModel

    /// The sheet's height: the bar, the state, a row per mark and the note.
    static func height(marks: Int) -> CGFloat {
        CGFloat(190 + (marks > 0 ? 70 + 66 * marks : 0))
    }
    @Environment(\.dismiss) private var dismiss
    /// Set when it is shown in the iPad's column instead of a sheet.
    var onClose: (() -> Void)?

    var body: some View {
        NavigationStack {
            List {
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
                if !model.skips.isEmpty {
                    Section {
                        ForEach(Array(model.skips.sorted { $0.from < $1.from }.enumerated()), id: \.offset) { _, s in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Circle().fill(PlayerScrubber.color(s.kind)).opacity(s.isHint ? 0.45 : 1)
                                        .frame(width: 8, height: 8)
                                    Text("\(SkipInfo.name(s.kind)) \(Timecode.display(s.from))–\(Timecode.display(s.to))")
                                }
                                let o = SkipInfo.origin(s, dub: model.current)
                                Text("\(o.whose) · \(o.from) · \(model.skipsByItself(s) ? "пропускается сам" : "кнопкой")")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } footer: {
                        Text("Сами пропускаются метки вашей озвучки, остальные — кнопкой.")
                    }
                }
            }
            .navigationTitle("Пропуски")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { if let onClose { onClose() } else { dismiss() } }
                }
            }
        }
    }
}
