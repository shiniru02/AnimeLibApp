import SwiftUI

// MARK: - Episode row

/// YouTube-style row of episodes with frames, scrolled to the one playing.
struct EpisodeStrip: View {
    let model: PlayerModel
    /// A list down the iPad's right column instead of a row.
    var vertical = false
    let showAll: () -> Void

    private var sync: SiteSync { SiteSync.shared }
    private var watchLine: Int? { sync.watchedLine(slug: model.anime.slug, episodes: model.episodes) }

    var body: some View {
        if vertical { column } else { row }
    }

    private var header: some View {
        SectionHeader("Серии") { allButton }
            .padding(.horizontal, 16)
    }

    /// «760 из 1 180  Все ›»: where we are, and the whole list.
    private var allButton: some View {
        Button(action: showAll) {
            HStack(spacing: 8) {
                Text("\(model.episode.number) из \(model.episodes.count)")
                    .font(.meta)
                    .foregroundStyle(.secondary)
                AllLink()
            }
        }
        .buttonStyle(.plain)
    }

    /// Scrolled by the column itself, which brings the current one into view.
    private var column: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(around) { ep in
                    Button {
                        guard ep != model.episode else { return }
                        Task { await model.load(ep, resume: true) }
                    } label: {
                        line(ep)
                    }
                    .buttonStyle(.plain)
                    .id(ep.id)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(around) { ep in
                            Button {
                                guard ep != model.episode else { return }
                                Task { await model.load(ep, resume: true) }
                            } label: {
                                card(ep)
                            }
                            .buttonStyle(.plain)
                            .id(ep.id)
                        }
                    }
                }
                // A margin of the scroll view rather than of its content, so
                // scrolling to the current card stops 16 pt from the edge
                // like the rest of the screen, not at the very edge.
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .scrollIndicators(.hidden)
                .task(id: model.episode.id) {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    withAnimation { proxy.scrollTo(model.episode.id, anchor: .leading) }
                }
            }
        }
    }

    /// The episodes near the current one (all of them for a short series):
    /// a row of a thousand cards took long to scroll to the current one.
    /// «Все» opens the whole list.
    private var around: [Episode] {
        let all = model.episodes
        guard all.count > 60, let i = model.index else { return all }
        let hi = min(all.count, max(i + 40, 50))
        let lo = max(0, hi - 50)
        return Array(all[lo..<hi])
    }

    private func card(_ ep: Episode) -> some View {
        let isCurrent = ep == model.episode
        let watched = sync.isWatched(ep, line: watchLine)
        return VStack(alignment: .leading, spacing: 6) {
            thumb(ep, isCurrent: isCurrent, watched: watched, width: 252)
            HStack(spacing: 6) {
                Text(ep.title)
                    .font(.cardTitle)
                    .lineLimit(1)
                if Fillers.shared.isFiller(ep, slug: model.anime.slug) { FillerBadge() }
            }
            Text(status(ep, isCurrent: isCurrent, watched: watched))
                .font(.meta)
                .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                .lineLimit(1)
        }
        .frame(width: 252)
        .contentShape(Rectangle())
    }

    /// One episode in the iPad's column: the frame on the left, the words beside it.
    private func line(_ ep: Episode) -> some View {
        let isCurrent = ep == model.episode
        let watched = sync.isWatched(ep, line: watchLine)
        return HStack(alignment: .top, spacing: 12) {
            thumb(ep, isCurrent: isCurrent, watched: watched, width: 168)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(ep.title)
                        .font(.cardTitle)
                        .lineLimit(1)
                    if Fillers.shared.isFiller(ep, slug: model.anime.slug) { FillerBadge() }
                }
                // There is room here for the name as well as the state.
                let name = ep.shownName(in: model.anime.slug) ?? ""
                let state = status(ep, isCurrent: isCurrent, watched: watched)
                if !name.isEmpty, name != state {
                    Text(name)
                        .font(.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(state)
                    .font(.meta)
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func thumb(_ ep: Episode, isCurrent: Bool, watched: Bool, width: CGFloat) -> some View {
        let fraction: Double? = isCurrent
            ? (model.length > 0 ? model.position / model.length : nil)
            : Store.shared.progress[ep.id].flatMap { $0.watched ? nil : $0.fraction }
        return EpisodeThumb(episodeId: ep.id, fallback: model.anime.cover)
            .frame(width: width, height: (width * 142 / 252).rounded())
            .overlay(alignment: .topLeading) {
                if isCurrent {
                    Badge(text: "СЕЙЧАС").padding(6)
                }
            }
            .overlay(alignment: .bottom) {
                if watched && !isCurrent {
                    Rectangle().fill(Color.accentColor).frame(height: 3)
                } else if let fraction, fraction > 0.01 {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.3))
                            Rectangle().fill(Color.accentColor).frame(width: g.size.width * min(fraction, 1))
                        }
                    }
                    .frame(height: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay {
                if isCurrent {
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
    }

    private func status(_ ep: Episode, isCurrent: Bool, watched: Bool) -> String {
        if isCurrent {
            if model.length > 0 {
                let left = Int((model.length - model.position) / 60)
                return left > 0 ? "Осталось \(left) мин" : "Смотрите сейчас"
            }
            return "Смотрите сейчас"
        }
        if watched { return "✓ Просмотрена" }
        if ep == model.next { return "Следующая" }
        return ep.shownName(in: model.anime.slug) ?? " "
    }
}
