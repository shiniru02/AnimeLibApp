import SwiftUI

/// How the episode list of a title page is shown. The last choice holds
/// for every title.
enum EpisodeOrder: String, CaseIterable, Identifiable {
    case oldest, newest, downloaded, unwatched

    /// A new key: the default became «Непросмотренные», and an older stored
    /// «Старые» would hide that.
    static let key = "episodeOrder2"

    static let byTitleKey = "episodeOrderByTitle"

    /// Each title remembers its own order; one never picked shows the
    /// unwatched episodes.
    static func stored(for slug: String) -> String {
        (UserDefaults.standard.dictionary(forKey: byTitleKey) as? [String: String])?[slug]
            ?? EpisodeOrder.unwatched.rawValue
    }

    static func store(_ o: EpisodeOrder, for slug: String) {
        var all = UserDefaults.standard.dictionary(forKey: byTitleKey) as? [String: String] ?? [:]
        all[slug] = o.rawValue
        UserDefaults.standard.set(all, forKey: byTitleKey)
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oldest: return "С первой серии"
        case .newest: return "С последней серии"
        case .downloaded: return "Скачанные"
        case .unwatched: return "Непросмотренные"
        }
    }

    /// Shorter, for the button; always one line. `narrow` is for small
    /// screens, where the long word would push the row apart.
    func short(narrow: Bool) -> String {
        switch self {
        case .oldest: return "С первой"
        case .newest: return "С последней"
        case .downloaded: return "Скачанные"
        case .unwatched: return narrow ? "Не смотрел" : "Непросмотренные"
        }
    }

    var empty: String {
        switch self {
        case .downloaded: return "Скачанных серий нет"
        case .unwatched: return "Все серии просмотрены"
        default: return ""
        }
    }
}

/// Episodes being picked on a title page, to download or delete several at
/// once. While it is on, the tab bar slides away and the picking bar takes
/// its place.
///
/// The picking bar is drawn at the app's root, above the player's small
/// window (which moves up over it), like the tab bar; the title page fills
/// in what the bar shows and what its buttons do.
@MainActor
@Observable
final class EpisodeSelection {
    static let shared = EpisodeSelection()
    var active = false
    var toDownload = 0
    var toDelete = 0
    var dubs: [DubChoice] = []
    var dub: DubChoice?
    /// The bar's height as drawn, for the small player window to rest above.
    var barHeight: CGFloat = 120
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onDownload: () -> Void = {}
    @ObservationIgnored var onDelete: () -> Void = {}
    private init() {}
}

/// The picking bar in its place at the bottom of the screen, while picking.
/// It slides away while the player is open, as the tab bar does.
struct SelectionBarHost: View {
    let safeBottom: CGFloat
    var player: ObjectIdentifier?
    @AppStorage(Prefs.Key.quality) private var quality = 0
    private var sel: EpisodeSelection { EpisodeSelection.shared }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear.allowsHitTesting(false)
            if sel.active {
                SelectionBar(toDownload: sel.toDownload, toDelete: sel.toDelete, dubs: sel.dubs,
                             dub: Binding(get: { EpisodeSelection.shared.dub },
                                          set: { EpisodeSelection.shared.dub = $0 }),
                             quality: $quality,
                             close: { EpisodeSelection.shared.onClose() },
                             download: { EpisodeSelection.shared.onDownload() },
                             delete: { EpisodeSelection.shared.onDelete() })
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        guard abs(EpisodeSelection.shared.barHeight - h) > 0.5 else { return }
                        withAnimation(.snappy(duration: 0.25)) { EpisodeSelection.shared.barHeight = h }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, AppTabBar.bottomGap(safeBottom))
                    .modifier(PlayerOpenHiding(player: player))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}

/// The round mark in front of an episode while picking.
struct SelectMark: View {
    let selected: Bool
    let item: DownloadItem?

    var body: some View {
        ZStack {
            if selected {
                Circle().fill(Color.accentColor)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
            } else if let item, item.state == .done || item.isActive {
                DownloadIcon(item: item, available: true)
            } else {
                Circle().strokeBorder(Color.secondary.opacity(0.7), lineWidth: 2)
            }
        }
        .frame(width: 24, height: 24)
        .animation(.spring(duration: 0.2), value: selected)
    }
}

/// One dub offered for downloading.
struct DubChoice: Hashable, Identifiable {
    let teamId: Int?
    let name: String
    var id: String { "\(teamId ?? -1)|\(name)" }
}

/// What takes the tab bar's place while episodes are picked: dub, quality
/// and rough size on top, then close, download and delete.
struct SelectionBar: View {
    let toDownload: Int
    let toDelete: Int
    let dubs: [DubChoice]
    @Binding var dub: DubChoice?
    @Binding var quality: Int
    let close: () -> Void
    let download: () -> Void
    let delete: () -> Void

    private static let qualities: [Int] = [0, 1080, 720, 480]

    private var downloadTitle: String { toDownload > 0 ? "Скачать \(toDownload)" : "Выберите серии" }

    private static func qualityName(_ q: Int) -> String { q == 0 ? "Лучшее" : "\(q)p" }

    /// A rough size: about this much per episode of 24 minutes.
    private var estimate: String? {
        guard toDownload > 0 else { return nil }
        let perEpisode: Double
        switch quality {
        case 480: perEpisode = 140
        case 720: perEpisode = 230
        default: perEpisode = 400
        }
        let mb: Double = perEpisode * Double(toDownload)
        if mb < 1000 { return "≈ \(Int(mb)) МБ" }
        let gb = (mb / 1000).formatted(.number.precision(.fractionLength(1)))
        return "≈ \(gb) ГБ"
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(dubs) { d in
                        Button {
                            dub = d
                        } label: {
                            if d == dub { Label(d.name, systemImage: "checkmark") } else { Text(d.name) }
                        }
                    }
                } label: {
                    chip(dub?.name ?? "Озвучка")
                }
                .disabled(dubs.isEmpty)
                Menu {
                    ForEach(Self.qualities, id: \.self) { q in
                        Button {
                            quality = q
                        } label: {
                            if q == quality {
                                Label(Self.qualityName(q), systemImage: "checkmark")
                            } else {
                                Text(verbatim: Self.qualityName(q))
                            }
                        }
                    }
                } label: {
                    chip(Self.qualityName(quality))
                }
                Spacer(minLength: 0)
                if let estimate {
                    Text(estimate)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 46, height: 46)
                        .background(Color.primary.opacity(0.1), in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel("Закончить выбор")
                if toDownload > 0 || toDelete == 0 {
                    Button(action: download) {
                        Label(downloadTitle, systemImage: "arrow.down.to.line")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(Color.accentColor.opacity(toDownload > 0 ? 1 : 0.4), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .disabled(toDownload == 0)
                }
                if toDelete > 0 {
                    Button(role: .destructive, action: delete) {
                        Label("Удалить \(toDelete)", systemImage: "trash")
                            .font(.headline)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 16)
                            .frame(maxWidth: toDownload > 0 ? nil : .infinity, minHeight: 46)
                            .background(Color.red.opacity(0.16), in: Capsule())
                            .contentShape(Capsule())
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .sensoryFeedback(.selection, trigger: toDownload + toDelete)
    }

    private func chip(_ text: String) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
        }
        .font(.chip)
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Color.primary.opacity(0.08), in: Capsule())
    }
}

/// The sort list in its popover: a header and four rows with a checkmark,
/// built like the dub list in the player.
struct OrderList: View {
    let order: EpisodeOrder
    let pick: (EpisodeOrder) -> Void

    private static let rowHeight: CGFloat = 40
    private static let headerHeight: CGFloat = 30
    private static let listHeight: CGFloat = 12 + 30 + 4 * 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Показывать серии")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(height: Self.headerHeight, alignment: .bottom)
            ForEach(EpisodeOrder.allCases) { o in
                row(o)
            }
        }
        .padding(.vertical, 6)
        // As wide as the longest line.
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: Self.listHeight, alignment: .top)
    }

    private func row(_ o: EpisodeOrder) -> some View {
        Button { pick(o) } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .opacity(o == order ? 1 : 0)
                    .frame(width: 16)
                Text(o.title)
                    .font(.body)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
