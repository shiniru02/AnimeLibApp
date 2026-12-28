import SwiftUI

/// The dub list: AnimeLib's player first, then Kodik, favorites marked ★.
struct DubList: View {
    let model: PlayerModel
    let done: () -> Void

    private static let rowHeight: CGFloat = 40
    private static let headerHeight: CGFloat = 30

    private var height: CGFloat {
        var h: CGFloat = 12
        if !model.nativeTranslations.isEmpty {
            h += Self.headerHeight + CGFloat(model.nativeTranslations.count) * Self.rowHeight
        }
        if !model.kodikTranslations.isEmpty {
            h += Self.headerHeight + CGFloat(model.kodikTranslations.count) * Self.rowHeight
        }
        return min(h, 420)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                section("Плеер AnimeLib", model.nativeTranslations)
                section("Kodik", model.kodikTranslations)
            }
            .padding(.vertical, 6)
        }
        .scrollBounceBehavior(.basedOnSize)
        // As wide as the longest name, no empty tail before the stars.
        .fixedSize(horizontal: true, vertical: false)
        // Up to the rows' height, but the popover may make it shorter (a phone on
        // its side): then the list scrolls from its top instead of being cut off.
        .frame(idealHeight: height, maxHeight: height)
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [Translation]) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(height: Self.headerHeight, alignment: .bottom)
            ForEach(items) { t in
                HStack(spacing: 0) {
                    Button {
                        done()
                        if t != model.current { Task { await model.select(t) } }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tint)
                                .opacity(t == model.current ? 1 : 0)
                                .frame(width: 16)
                            Text(t.team)
                                .font(.body)
                                .lineLimit(1)
                                .frame(maxWidth: 190, alignment: .leading)
                            Spacer(minLength: 8)
                        }
                        .padding(.leading, 12)
                        .frame(height: Self.rowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // The favourite dub: first everywhere, and the one
                    // «Смотрю» in the feed waits for.
                    if t.teamId != nil {
                        let on = TranslationPicker.isFavorite(t, slug: model.anime.slug)
                        Button { Store.shared.toggleFavorite(t, slug: model.anime.slug) } label: {
                            Image(systemName: on ? "star.fill" : "star")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(on ? Color.yellow : Color.secondary.opacity(0.6))
                                .frame(width: 44, height: Self.rowHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(on ? "Любимая озвучка" : "Сделать любимой")
                    }
                }
            }
        }
    }
}

/// The download button's look: an arrow, a filling ring while it downloads,
/// a filled arrow once it is on the phone.
struct DownloadIcon: View {
    let item: DownloadItem?
    let available: Bool

    static func label(_ item: DownloadItem?) -> String {
        switch item?.state {
        case nil: return "Скачать серию"
        case .waiting?, .downloading?: return "Скачивается, отменить"
        case .done?: return "Скачано"
        case .failed?: return "Не скачалось"
        }
    }

    var body: some View {
        switch item?.state {
        case nil:
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(available ? Color.primary : Color.secondary)
        case .waiting?, .downloading?:
            let f: Double = max(item?.fraction ?? 0, 0.04)
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.18), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: f)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.5), value: f)
                Image(systemName: "stop.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 22, height: 22)
        case .done?:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.accentColor)
        case .failed?:
            Image(systemName: "exclamationmark.arrow.circlepath")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.orange)
        }
    }
}

/// What the download button opens: qualities to download, or what is on
/// the phone already.
struct DownloadPopover: View {
    let model: PlayerModel
    let done: () -> Void

    private var dm: DownloadManager { DownloadManager.shared }

    var body: some View {
        let item = dm.item(model.episode.id)
        VStack(alignment: .leading, spacing: 0) {
            if let item {
                saved(item)
            } else if let t = model.current, !model.qualityChoices.isEmpty {
                Text("Скачать серию")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .frame(height: 30, alignment: .bottom)
                ForEach(model.qualityChoices, id: \.self) { q in
                    Button {
                        done()
                        Task {
                            await dm.start(anime: model.anime, animeId: model.animeId, episodes: model.episodes,
                                           episode: model.episode, translation: t, quality: q)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tint)
                                .frame(width: 16)
                            Text(verbatim: "\(q)p")
                                .font(.body.monospacedDigit())
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text("Kodik не дал файл. Попробуйте другую озвучку.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
            }
        }
        .padding(.vertical, 6)
        // The qualities take only their own width; what is on the phone keeps room for its lines.
        .frame(width: listsQualities ? nil : 236, alignment: .leading)
        .fixedSize(horizontal: listsQualities, vertical: false)
    }

    private var listsQualities: Bool {
        dm.item(model.episode.id) == nil && model.current != nil && !model.qualityChoices.isEmpty
    }

    @ViewBuilder
    private func saved(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title(item))
                .font(.subheadline.weight(.semibold))
            Text(detail(item))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if item.isActive {
                ProgressView(value: item.fraction)
                    .tint(.accentColor)
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        Divider().padding(.vertical, 4)
        if item.state == .failed {
            row("Повторить", icon: "arrow.clockwise") { dm.retry(item.id) }
        }
        if item.isActive {
            // One big button, the whole width of the window.
            Button {
                done()
                dm.cancel(item.id)
            } label: {
                Label("Остановить загрузку", systemImage: "stop.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(Color.red, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .accessibilityLabel("Остановить загрузку и убрать серию")
        } else {
            row(item.state == .done ? "Удалить с телефона" : "Убрать", icon: "trash", role: .destructive) {
                dm.delete(item.id)
            }
        }
    }

    private func title(_ item: DownloadItem) -> String {
        switch item.state {
        case .waiting: return "В очереди"
        case .downloading: return "Скачивается · \(Int(item.fraction * 100))%"
        case .done: return "Скачано"
        case .failed: return "Не скачалось"
        }
    }

    private func detail(_ item: DownloadItem) -> String {
        var parts = [item.translation.team, "\(item.quality)p"]
        if item.total > 0 {
            parts.append(item.isActive
                ? "\(Self.size(item.received)) из \(Self.size(item.total))"
                : Self.size(item.total))
        }
        if item.state == .failed, let e = item.error { parts.append(e) }
        return parts.joined(separator: " · ")
    }

    static func size(_ bytes: Int64) -> String {
        ByteText.string(bytes)
    }

    private func row(_ title: String, icon: String, role: ButtonRole? = nil,
                     action: @escaping () -> Void) -> some View {
        Button(role: role) {
            done()
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.body)
                .foregroundStyle(role == .destructive ? Color.red : Color.primary)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The quality list: just the numbers, in one column next to the checkmark.
struct QualityList: View {
    let model: PlayerModel
    let qualities: [Int]
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(qualities, id: \.self) { q in
                Button {
                    done()
                    if q != model.quality { Task { await model.setQuality(q) } }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tint)
                            .opacity(q == model.quality ? 1 : 0)
                            .frame(width: 16)
                        // Verbatim, so 1080 isn't shown as "1 080".
                        Text(verbatim: "\(q)p")
                            .font(.body.monospacedDigit())
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(width: 112, height: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }
}
