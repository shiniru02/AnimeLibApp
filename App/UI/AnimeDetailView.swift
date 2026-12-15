import SwiftUI

struct PlayRequest: Identifiable {
    let id = UUID()
    let episode: Episode
}

/// Title page laid out like Aidoku's manga page: cover and title on top,
/// labels, description, tags, a big watch button and the episode list.
struct AnimeDetailView: View {
    let anime: Anime
    let namespace: Namespace.ID

    @State private var details: AnimeDetails?
    @State private var episodes: [Episode] = []
    @State private var loading = true
    @State private var error: String?
    @State private var descriptionExpanded = false
    @State private var newestFirst = false
    @State private var playing: PlayRequest?

    private var store: Store { Store.shared }
    private var shown: Anime { details?.anime ?? anime }
    private var siteURL: URL? { URL(string: "\(Prefs.site)/ru/anime/\(anime.slug)") }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                if let error, details == nil {
                    ErrorView(message: error) { Task { await load() } }
                        .padding(.top, 40)
                } else {
                    episodeList
                }
            }
            .padding(.top, 10)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let siteURL {
                        Link(destination: siteURL) { Label("Открыть на сайте", systemImage: "safari") }
                        ShareLink(item: siteURL) { Label("Поделиться", systemImage: "square.and.arrow.up") }
                    }
                    Button {
                        withAnimation { newestFirst.toggle() }
                    } label: {
                        Label(newestFirst ? "Сначала первые серии" : "Сначала новые серии",
                              systemImage: "arrow.up.arrow.down")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .task {
            if details == nil { await load() }
        }
        .refreshable { await load() }
        .fullScreenCover(item: $playing) { req in
            PlayerScreen(anime: shown, episodes: episodes, start: req.episode)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 12) {
                CoverView(url: shown.cover ?? anime.cover)
                    .frame(width: 114)

                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    Text(shown.title)
                        .font(.system(.title2).weight(.semibold))
                        .lineLimit(4)
                        .minimumScaleFactor(0.75)
                        .textSelection(.enabled)
                        .padding(.bottom, 4)
                    if let sub = shown.subtitle {
                        Text(sub)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .padding(.bottom, 6)
                    }
                    labels
                        .padding(.bottom, 8)
                    actionButtons
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 171)
            .padding(.horizontal, 20)
            .padding(.bottom, 14)

            if let summary = details?.summary, !summary.isEmpty {
                ExpandableText(text: summary, expanded: $descriptionExpanded)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }

            if let genres = details?.genres, !genres.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(Set(genres)).sorted(), id: \.self) { TagView(text: $0) }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 16)
                .transition(.opacity)
            }

            Button {
                if let ep = nextEpisode { playing = PlayRequest(episode: ep) }
            } label: {
                if loading && episodes.isEmpty {
                    Text("Загрузка…")
                } else {
                    Text(watchButtonTitle)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .overlay(alignment: .bottom) {
                if let ep = nextEpisode, let p = store.progress[ep.id], !p.watched, p.fraction > 0.01 {
                    GeometryReader { g in
                        Capsule()
                            .fill(.white.opacity(0.85))
                            .frame(width: max(g.size.width * p.fraction, 4), height: 3)
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
                    .allowsHitTesting(false)
                }
            }
            .disabled(nextEpisode == nil)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .animation(.default, value: details != nil)
    }

    private var labels: some View {
        HStack(spacing: 6) {
            if let status = shown.status { LabelView(text: status) }
            if let type = shown.type { LabelView(text: type) }
            if let year = shown.year { LabelView(text: year) }
            if let rating = shown.rating {
                LabelView(text: "★ \(rating)", background: .yellow.opacity(0.25))
            }
            if let age = shown.ageRestriction, age.contains("18") {
                LabelView(text: age, background: .red.opacity(0.3))
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            if let siteURL {
                Link(destination: siteURL) { Image(systemName: "safari") }
                    .buttonStyle(ActionButtonStyle())
                ShareLink(item: siteURL) { Image(systemName: "square.and.arrow.up") }
                    .buttonStyle(ActionButtonStyle())
            }
        }
    }

    // MARK: Episodes

    private var nextEpisode: Episode? {
        guard !episodes.isEmpty else { return nil }
        if let last = store.lastEntry(anime.slug),
           let i = episodes.firstIndex(where: { $0.id == last.episodeId }) {
            let watched = store.progress[last.episodeId]?.watched ?? false
            return watched && i + 1 < episodes.count ? episodes[i + 1] : episodes[i]
        }
        return episodes.first
    }

    private var watchButtonTitle: String {
        guard let ep = nextEpisode else { return "Серий пока нет" }
        if let p = store.progress[ep.id], !p.watched, p.position > 10 {
            return "Продолжить · \(ep.title) с \(NativeControls.time(p.position))"
        }
        if store.lastEntry(anime.slug) != nil { return "Продолжить · \(ep.title)" }
        return "Смотреть · \(ep.title)"
    }

    private var multiSeason: Bool { Set(episodes.map(\.season)).count > 1 }

    private var episodeList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(episodes.isEmpty ? (loading ? "" : "Нет серий") : "\(episodes.count) \(plural(episodes.count))")
                    .font(.headline)
                Spacer()
                if !episodes.isEmpty {
                    Button {
                        withAnimation { newestFirst.toggle() }
                    } label: {
                        Image(systemName: newestFirst ? "arrow.up" : "arrow.down")
                    }
                    .buttonStyle(ActionButtonStyle())
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            Divider()

            if loading && episodes.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(30)
            }

            ForEach(newestFirst ? Array(episodes.reversed()) : episodes) { ep in
                Button {
                    playing = PlayRequest(episode: ep)
                } label: {
                    EpisodeRow(episode: ep, season: multiSeason ? ep.season : nil,
                               progress: store.progress[ep.id],
                               isLast: store.lastEntry(anime.slug)?.episodeId == ep.id)
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 20)
            }
        }
    }

    private func plural(_ n: Int) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return "серия" }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return "серии" }
        return "серий"
    }

    private func load() async {
        loading = true
        error = nil
        async let d = API.shared.details(anime.slug)
        async let e = API.shared.episodes(anime.slug)
        do {
            let (dd, ee) = try await (d, e)
            withAnimation {
                details = dd
                episodes = ee
            }
        } catch {
            if details == nil { self.error = error.localizedDescription }
            log("Тайтл \(anime.slug): \(error.localizedDescription)")
        }
        loading = false
    }
}

struct EpisodeRow: View {
    let episode: Episode
    let season: String?
    let progress: EpisodeProgress?
    let isLast: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isLast {
                        Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                    }
                    Text(episode.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(progress?.watched == true ? .secondary : .primary)
                }
                let sub = [season.map { "Сезон \($0)" }, episode.name].compactMap { $0 }.joined(separator: " · ")
                if !sub.isEmpty {
                    Text(sub)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let p = progress, !p.watched, p.fraction > 0.02 {
                    ProgressView(value: p.fraction)
                        .tint(.accentColor)
                        .frame(maxWidth: 140)
                }
            }
            Spacer()
            if progress?.watched == true {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "play.fill")
                    .font(.footnote)
                    .foregroundStyle(.tint)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}
