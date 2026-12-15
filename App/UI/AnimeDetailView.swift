import SwiftUI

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

    private var store: Store { Store.shared }
    private var sync: SiteSync { SiteSync.shared }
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
        .onAppear { if !episodes.isEmpty { prepareNext() } }
        .onDisappear { NowPlaying.shared.titleClosed(slug: anime.slug) }
        .refreshable { await load() }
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
                if let ep = nextEpisode { play(ep) }
            } label: {
                if loading && episodes.isEmpty {
                    Text("Загрузка…")
                } else {
                    Text(watchButtonTitle)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .overlay(alignment: .bottom) {
                if let f = resumeFraction, f > 0.01 {
                    GeometryReader { g in
                        Capsule()
                            .fill(.white.opacity(0.85))
                            .frame(width: max(g.size.width * f, 4), height: 3)
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
                    .allowsHitTesting(false)
                }
            }
            .disabled(nextEpisode == nil)
            .padding(.horizontal, 20)
            .padding(.bottom, sync.bookmarks[anime.slug] != nil ? 8 : 20)

            if let line = siteLine {
                Label(line, systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
            }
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

    /// Where you stopped: the site's record, or the app's when it is newer.
    private var resume: (episode: Episode, position: Double, fromSite: Bool)? {
        sync.resumePoint(slug: anime.slug, episodes: episodes)
    }

    private var nextEpisode: Episode? {
        guard !episodes.isEmpty else { return nil }
        return resume?.episode ?? episodes.first
    }

    private var resumeFraction: Double? {
        guard let r = resume, r.position > 10 else { return nil }
        let length = store.progress[r.episode.id]?.duration ?? 0
        return length > 0 ? min(r.position / length, 1) : nil
    }

    private var watchButtonTitle: String {
        guard let ep = nextEpisode else { return "Серий пока нет" }
        if let r = resume {
            return r.position > 10 ? "Продолжить · \(ep.title) с \(Timecode.display(r.position))" : "Продолжить · \(ep.title)"
        }
        return "Смотреть · \(ep.title)"
    }

    private var siteLine: String? {
        guard sync.bookmarks[anime.slug] != nil, !episodes.isEmpty else { return nil }
        let done = episodes.filter { sync.isWatched($0, slug: anime.slug, episodes: episodes) }.count
        return "Как на сайте: просмотрено \(done) из \(episodes.count)"
    }

    private var multiSeason: Bool { Set(episodes.map(\.season)).count > 1 }

    // A Group, not a VStack: each row becomes its own item of the lazy stack,
    // so frames load only for the rows on screen, not for the whole list.
    @ViewBuilder
    private var episodeList: some View {
        Group {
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
                    play(ep)
                } label: {
                    EpisodeRow(episode: ep, season: multiSeason ? ep.season : nil,
                               progress: store.progress[ep.id],
                               watched: sync.isWatched(ep, slug: anime.slug, episodes: episodes),
                               resumeAt: resume?.episode == ep ? resume?.position : nil,
                               isLast: resume?.episode == ep,
                               fallback: details?.background ?? shown.cover)
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 20)
            }
        }
    }

    /// Ready ahead of the tap on «Продолжить»: the episode is opened and
    /// moved to the spot, paused, so the tap only has to start it.
    private func prepareNext() {
        guard let ep = nextEpisode else { return }
        if NowPlaying.shared.model == nil {
            NowPlaying.shared.prepare(anime: shown, episodes: episodes, episode: ep)
        } else {
            // Something is already playing: only the server and the file are warmed.
            VideoWarmup.shared.warm(slug: anime.slug, episode: ep)
        }
    }

    private func play(_ ep: Episode) {
        NowPlaying.shared.open(anime: shown, episodes: episodes, start: ep)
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
        async let site: SiteBookmark? = SiteSync.shared.refresh(anime.slug)
        _ = await site
        do {
            let (dd, ee) = try await (d, e)
            withAnimation {
                details = dd
                episodes = ee
            }
            prepareNext()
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
    let watched: Bool
    let resumeAt: Double?
    let isLast: Bool
    let fallback: URL?
    @State private var duration: Double?

    private var fraction: Double? {
        if watched { return 1 }
        if let p = progress, p.fraction > 0.02 { return p.fraction }
        if let at = resumeAt, let d = duration ?? progress?.duration, d > 0 { return min(at / d, 1) }
        return nil
    }

    private var statusLine: String? {
        if watched { return "✓ Просмотрена" }
        if let at = resumeAt, at > 10 { return "Остановились на \(Timecode.display(at))" }
        if let p = progress, p.position > 10 { return "Остановились на \(Timecode.display(p.position))" }
        return nil
    }

    var body: some View {
        HStack(spacing: 12) {
            EpisodeThumb(episodeId: episode.id, fallback: fallback, duration: $duration)
                .frame(width: 168, height: 95)
                .overlay(alignment: .bottomTrailing) {
                    if let duration {
                        Text(Timecode.display(duration))
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 3))
                            .padding(.trailing, 4)
                            .padding(.bottom, fraction != nil ? 6 : 4)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let fraction {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.white.opacity(0.3))
                                Rectangle().fill(Color.accentColor).frame(width: g.size.width * fraction)
                            }
                        }
                        .frame(height: 3)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    if isLast && !watched {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(episode.title)
                    .font(.system(size: 15, weight: isLast ? .bold : .medium))
                    .foregroundStyle(watched ? .secondary : .primary)
                let sub = [season.map { "Сезон \($0)" }, episode.name].compactMap { $0 }.joined(separator: " · ")
                if !sub.isEmpty {
                    Text(sub)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let statusLine {
                    Text(statusLine)
                        .font(.footnote)
                        .foregroundStyle(watched ? Color.secondary : Color.accentColor)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}
