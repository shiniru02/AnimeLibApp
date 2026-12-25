import SwiftUI

/// Episodes saved on the phone, grouped by title. They play without
/// internet; what is watched offline goes to the site once it is back.
struct DownloadsView: View {
    @State private var confirmAll = false
    @Namespace private var ns

    private var dm: DownloadManager { DownloadManager.shared }

    private struct TitleGroup: Identifiable {
        let anime: Anime
        let items: [DownloadItem]
        var id: String { anime.slug }
    }

    private var groups: [TitleGroup] {
        let bySlug = Dictionary(grouping: dm.items.values) { $0.anime.slug }
        return bySlug.values.compactMap { list -> TitleGroup? in
            guard let first = list.first else { return nil }
            let sorted = list.sorted { $0.episode.itemNumber < $1.episode.itemNumber }
            return TitleGroup(anime: first.anime, items: sorted)
        }
        .sorted { a, b in
            let la = a.items.map(\.added).max() ?? .distantPast
            let lb = b.items.map(\.added).max() ?? .distantPast
            return la > lb
        }
    }

    var body: some View {
        let hasItems = !dm.items.isEmpty
        let cache = SmartCache.shared
        let hasList = hasItems || !cache.entries.isEmpty
        NavigationStack(path: TabRouter.shared.path(.downloads)) {
            VStack(alignment: .leading, spacing: 0) {
                if !hasList {
                    ContentUnavailableView {
                        Label("Пока ничего не скачано", systemImage: "arrow.down.circle")
                    } description: {
                        Text("Скачать серию — стрелка под видео.")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .updateOffered()
                } else {
                    List {
                        if !SiteSync.shared.online {
                            Label("Нет интернета. Прогресс отправится на сайт позже.",
                                  systemImage: "wifi.slash")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(groups) { g in
                            Section {
                                ForEach(g.items) { item in
                                    row(item, group: g)
                                }
                            } header: {
                                header(g)
                            }
                            // Saved for offline; looked up again once a week.
                            .task(id: g.id) { await Fillers.shared.load(g.anime) }
                        }
                        // What «Умное воспроизведение» holds: a tap plays it,
                        // the one coming in has its bar right under it. Not
                        // downloads: no island, no notices.
                        if !cache.entries.isEmpty {
                            Section("В кэше") {
                                ForEach(cache.sortedEntries) { e in
                                    CacheEntryRow(entry: e, fraction: cache.active.flatMap { $0.id == e.id ? $0.fraction : nil },
                                                  play: { playCached(e) })
                                }
                            }
                        }
                        if hasItems {
                            Section {
                            } footer: {
                                Text("Занято на телефоне: \(DownloadPopover.size(dm.bytesOnDisk))")
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .contentMargins(.top, 8, for: .scrollContent)
                    .tabBarRoom()
                    .updateOffered()
                    .overlay(alignment: .top) {
                        TopFadeBar(color: Color(uiColor: .systemGroupedBackground), height: 10)
                    }
                }
            }
            .background(hasList ? Color(uiColor: .systemGroupedBackground) : Color(uiColor: .systemBackground))
            .animeDestinations(ns)
            .tabTitle("Скачанное", color: hasList ? Color(uiColor: .systemGroupedBackground) : Color(uiColor: .systemBackground))
            .toolbar {
                if hasItems {
                    PlainBarItem(.topBarTrailing) {
                        Button("Удалить всё", role: .destructive) { confirmAll = true }
                            .buttonStyle(.plain)
                            .foregroundStyle(.red)
                    }
                }
            }
            // The question comes out from under the button with its arrow
            // on it, and doesn't cover it. (With a narrower place to point
            // at, it stood beside it, over the title.)
            .overlay(alignment: .topTrailing) {
                Color.clear
                    .frame(width: 180, height: 1)
                    .padding(.trailing, 16)
                    .allowsHitTesting(false)
                    .confirmationDialog("Удалить все скачанные серии с телефона?", isPresented: $confirmAll,
                                        titleVisibility: .visible) {
                        Button("Удалить всё", role: .destructive) { withAnimation { dm.deleteAll() } }
                    }
            }
            .logsScreen("Скачанное")
        }
    }

    /// Plays an episode from the cache, as the history's cards do: the
    /// player takes the cached file itself. Not a download.
    private func playCached(_ e: SmartCache.Entry) {
        let cache = SmartCache.shared
        if cache.onPhone(e.id) != nil, let start = cache.knownEpisodes(e.slug).first(where: { $0.id == e.id }) {
            return NowPlaying.shared.openFromPhone(anime: cache.anime(e), episodes: cache.knownEpisodes(e.slug), start: start)
        }
        // Not here in full yet: the site is asked.
        let ask = NowPlaying.shared.beginAsk(e.slug)
        Task {
            defer { NowPlaying.shared.endAsk(ask) }
            let episodes = await SmartCache.shared.episodeList(e.slug)
            // Left, or removed it, before the site answered.
            guard NowPlaying.shared.ask == ask, SmartCache.shared.entries[e.id] != nil else { return }
            guard let start = episodes.first(where: { $0.id == e.id }) else { return }
            NowPlaying.shared.open(anime: SmartCache.shared.anime(e), episodes: episodes, start: start)
        }
    }

    private func header(_ g: TitleGroup) -> some View {
        // A heading, not a caption: white and as big as the rows' titles.
        HStack(spacing: 12) {
            CoverView(url: g.anime.cover, cornerRadius: Radius.small)
                .frame(width: 36)
            Text(g.anime.title)
                .font(.headline)
                .foregroundStyle(Color.primary)
                .lineLimit(2)
                .textCase(nil)
            Spacer(minLength: 0)
        }
        .padding(.bottom, 4)
    }

    private func row(_ item: DownloadItem, group: TitleGroup) -> some View {
        HStack(spacing: 8) {
        Button { tap(item, group: group) } label: {
            HStack(spacing: 12) {
                EpisodeThumb(episodeId: item.id, fallback: item.anime.cover)
                    .frame(width: 96, height: 54)
                    .overlay(alignment: .bottom) { watchedLine(item) }
                    .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                // The number, the episode's name, then the voice, quality and size.
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.episode.title)
                            .font(.cardTitle)
                            .lineLimit(1)
                        if Fillers.shared.isFiller(item.episode, slug: item.anime.slug) { FillerBadge() }
                    }
                    if let name = item.episode.shownName(in: item.anime.slug) {
                        Text(name)
                            .font(.meta)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(detail(item))
                        .font(.meta)
                        .foregroundStyle(item.state == .failed ? Color.orange : Color.secondary)
                        .lineLimit(2)
                    if item.isActive {
                        ProgressView(value: item.fraction)
                            .tint(.accentColor)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("download.\(item.id)")
        // While it downloads, the icon is its own button: one tap stops it.
        if item.isActive {
            Button {
                withAnimation { dm.cancel(item.id) }
            } label: {
                DownloadIcon(item: item, available: true)
                    .frame(width: 40, height: 40)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Остановить загрузку")
        } else if item.state == .failed {
            // A saved one needs no mark here: the whole screen is saved ones.
            DownloadIcon(item: item, available: true)
                .frame(width: 28, height: 28)
                .allowsHitTesting(false)
        }
        }
        .swipeActions {
            Button(role: .destructive) {
                withAnimation { item.isActive ? dm.cancel(item.id) : dm.delete(item.id) }
            } label: {
                Label(item.isActive ? "Отменить" : "Удалить", systemImage: item.isActive ? "xmark" : "trash")
            }
        }
    }

    @ViewBuilder
    private func watchedLine(_ item: DownloadItem) -> some View {
        if let p = Store.shared.progress[item.id], p.fraction > 0.02 {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.3))
                    Rectangle().fill(Color.accentColor).frame(width: g.size.width * min(p.fraction, 1))
                }
            }
            .frame(height: 3)
        }
    }

    private func detail(_ item: DownloadItem) -> String {
        var parts = [item.translation.team, "\(item.quality)p"]
        switch item.state {
        case .waiting:
            parts.append("в очереди")
        case .downloading:
            if item.total > 0 {
                parts.append("\(DownloadPopover.size(item.received)) из \(DownloadPopover.size(item.total))")
            }
        case .done:
            if item.total > 0 { parts.append(DownloadPopover.size(item.total)) }
        case .failed:
            parts = ["Не скачалось, повторить"]
        }
        return parts.joined(separator: " · ")
    }

    private func tap(_ item: DownloadItem, group: TitleGroup) {
        switch item.state {
        case .done:
            let title = dm.titles[group.anime.slug]
            let episodes = (title?.episodes.isEmpty == false) ? title!.episodes : group.items.map(\.episode)
            NowPlaying.shared.open(anime: group.anime, episodes: episodes, start: item.episode)
        case .failed:
            dm.retry(item.id)
        case .waiting, .downloading:
            break
        }
    }
}
