import SwiftUI

/// The feed: what's new and popular on the site, and its collections.
/// The rows used to live on the search page.
struct FeedView: View {
    @Namespace private var ns
    @State private var rows: [API.Sort: [Anime]] = FeedCache.saved?.rows ?? [:]
    @State private var errors: [API.Sort: String] = [:]
    @State private var updates: [LatestUpdate]? = FeedCache.saved?.updates
    /// Popular titles airing now.
    @State private var airing: [Anime]? = FeedCache.saved?.airing
    @State private var heroes: [FeedHero] = FeedCache.saved?.heroes ?? []
    @State private var fresh: [FreshForMe] = []
    /// Shown from the last launch until the fresh rows come.
    @State private var loaded: Set<API.Sort> = []
    @State private var loadedUpdates = false
    private var store = Store.shared
    private var auth = Auth.shared

    private static let sorts: [API.Sort] = [.views, .rate_avg]

    /// Titles watched lately, newest first: the «Продолжить просмотр» row.
    private var continuing: [HistoryEntry] {
        let since = Date().addingTimeInterval(-60 * 86_400)
        return Array(store.history.filter { $0.updated > since }.prefix(12))
    }

    var body: some View {
        NavigationStack(path: TabRouter.shared.path(.feed)) {
            VStack(alignment: .leading, spacing: 0) {
                FeedPageHeader("Лента")
                    .padding(.bottom, 6)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if !heroes.isEmpty {
                            FeedHeroCarousel(items: heroes, namespace: ns)
                        }
                        if !continuing.isEmpty {
                            section("Продолжить просмотр") { ContinueWatchingRow(entries: continuing) }
                        }
                        if !fresh.isEmpty {
                            section("Новые серии в «Смотрю»") { freshRow }
                        }
                        updatesRow
                        airingRow
                        row(.views)
                        row(.rate_avg)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 84)
                }
                .refreshable {
                    loaded = []
                    loadedUpdates = false
                    await loadAll()
                }
                .overlay(alignment: .top) {
                    TopFadeBar(color: Color(uiColor: .systemBackground), height: 10)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .animeDestinations(ns)
            .navigationDestination(for: FeedCollection.self) { c in
                AnimeGridScreen(title: c.name, namespace: ns) { page in
                    guard page == 1 else { return ([], false) }
                    return (try await API.shared.collection(c.id), false)
                }
                .toolbar(.visible, for: .navigationBar)
            }
        }
        .task { await loadAll() }
    }

    // MARK: Rows

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 16)
            content()
        }
    }

    private func header<V: Hashable>(_ title: String, value: V) -> some View {
        NavigationLink(value: value) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
    }

    private var freshRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(fresh) { f in
                    CaptionedCover(anime: f.anime, namespace: ns, caption: f.caption ?? f.update.caption,
                                   badge: "+\(f.unwatched)")
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var updatesRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            header("Новые серии", value: CatalogRoute(sort: .last_episode_at))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if let updates {
                        ForEach(updates) { u in
                            CaptionedCover(anime: u.anime, namespace: ns, caption: u.caption)
                        }
                    } else {
                        placeholders
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var airingRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Сейчас выходят")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if let airing {
                        ForEach(FeedText.withoutRepeats(airing)) { a in
                            CaptionedCover(anime: a, namespace: ns,
                                           caption: [a.type, a.rating.map { "★ \($0)" }].compactMap { $0 }.joined(separator: " · "))
                        }
                    } else {
                        placeholders
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func row(_ sort: API.Sort) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(sort.title, value: CatalogRoute(sort: sort))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if let items = rows[sort] {
                        ForEach(Array(FeedText.withoutRepeats(items).enumerated()), id: \.element.slug) { i, anime in
                            switch sort {
                            case .views:
                                // A ranking: the place in big numbers beside the cover.
                                HStack(alignment: .bottom, spacing: -6) {
                                    if i < 10 {
                                        Text("\(i + 1)")
                                            .font(.system(size: 64, weight: .heavy, design: .rounded))
                                            .foregroundStyle(.secondary.opacity(0.5))
                                            .offset(y: 8)
                                    }
                                    CaptionedCover(anime: anime, namespace: ns, caption: anime.type)
                                }
                            case .rate_avg:
                                CaptionedCover(anime: anime, namespace: ns, caption: anime.type,
                                               badge: anime.rating.map { "★ \($0)" })
                            default:
                                CaptionedCover(anime: anime, namespace: ns,
                                               caption: [anime.type, anime.year.map { String($0.suffix(4)) }]
                                                   .compactMap { $0 }.joined(separator: " · "))
                            }
                        }
                    } else if let error = errors[sort] {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Button("Повторить") { Task { await load(sort) } }
                                .font(.footnote.weight(.semibold))
                        }
                        .frame(height: 177)
                    } else {
                        placeholders
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var placeholders: some View {
        ForEach(0..<6, id: \.self) { _ in
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))
                .frame(width: 118, height: 177)
        }
    }

    // MARK: Loading

    /// Rows load one after another: four parallel requests at launch
    /// sometimes left the later rows waiting forever.
    private func loadAll() async {
        if !loadedUpdates { await loadUpdates() }
        await loadAiring()
        for sort in Self.sorts where !loaded.contains(sort) {
            await load(sort)
            if Task.isCancelled { return }
        }
        FeedCache.save(rows: rows, collections: nil, updates: updates, heroes: heroes, airing: airing)
        await loadFresh()
    }

    private func load(_ sort: API.Sort) async {
        errors[sort] = nil
        for attempt in 1...2 {
            do {
                let items = try await API.shared.catalog(page: 1, query: nil, sort: sort).items
                if rows[sort] != items { withAnimation { rows[sort] = items } }
                loaded.insert(sort)
                log("Лента «\(sort.title)»: \(items.count)")
                return
            } catch is CancellationError {
                return
            } catch let e as URLError where e.code == .cancelled {
                return
            } catch {
                log("Лента «\(sort.title)», попытка \(attempt): \(error.localizedDescription)")
                if attempt == 2, rows[sort] == nil { errors[sort] = error.localizedDescription }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// The site's latest updates, two pages: each title with the episode that came.
    private func loadUpdates() async {
        var all: [LatestUpdate] = []
        for page in 1...3 {
            guard let list = try? await API.shared.latestUpdates(page: page) else { break }
            all += list.filter { u in !all.contains { $0.id == u.id } }
        }
        log("Лента «Новые серии»: \(all.count) обновлений")
        guard !all.isEmpty else {
            if updates == nil { updates = [] }
            return
        }
        loadedUpdates = true
        if updates != all { withAnimation { updates = all } }
    }

    /// The most watched titles airing now, a row of their own and the cards on top.
    private func loadAiring() async {
        guard let list = try? await API.shared.catalog(page: 1, query: nil, sort: .views, airing: true).items,
              !list.isEmpty else { return }
        log("Лента «Сейчас выходят»: \(list.count)")
        if airing != list { withAnimation { airing = list } }
        await loadHeroes(from: list)
    }

    /// The cards on top: the first airing titles with their wide backgrounds.
    private func loadHeroes(from list: [Anime]) async {
        let picks = Array(FeedText.withoutRepeats(list).prefix(10))
        let found = await withTaskGroup(of: (Int, FeedHero)?.self) { group in
            for (i, a) in picks.enumerated() {
                group.addTask {
                    guard let d = try? await API.shared.details(a.slug) else { return nil }
                    return (i, FeedHero(anime: a, background: d.background, genres: d.genres))
                }
            }
            var out: [(Int, FeedHero)] = []
            for await r in group { if let r { out.append(r) } }
            // Those with a wide picture first.
            return out.sorted { a, b in
                let pa = a.1.background == nil ? 1 : 0, pb = b.1.background == nil ? 1 : 0
                return (pa, a.0) < (pb, b.0)
            }.map(\.1)
        }
        let six = Array(found.prefix(6))
        if !six.isEmpty, six != heroes { withAnimation { heroes = six } }
    }

    /// Titles in «Смотрю» that got episodes the user hasn't watched yet.
    private func loadFresh() async {
        guard let userId = auth.userId, let updates, !updates.isEmpty else { return }
        var watching: [Anime] = []
        for page in 1...3 {
            guard let r = try? await API.shared.bookmarks(userId: userId, folder: SiteSync.watchingFolder, page: page) else { break }
            watching += r.items
            if !r.hasNext { break }
        }
        let mine = Set(watching.map(\.slug))
        let candidates = updates.filter { mine.contains($0.anime.slug) }
        var found: [FreshForMe] = []
        for u in candidates {
            await SiteSync.shared.refreshIfStale(u.anime.slug)
            guard let episodes = try? await API.shared.episodes(u.anime.slug),
                  let resume = SiteSync.shared.resumePoint(slug: u.anime.slug, episodes: episodes),
                  let i = episodes.firstIndex(where: { $0.id == resume.episode.id }) else { continue }
            let line = SiteSync.shared.watchedLine(slug: u.anime.slug, episodes: episodes)
            var unwatched = Array(episodes[i...].filter { !SiteSync.shared.isWatched($0, line: line) })
            if let team = Prefs.favoriteDub {
                unwatched = await Self.inFavoriteDub(unwatched, team: team, title: u.anime.title)
            }
            if let last = unwatched.last {
                let caption = Prefs.favoriteDub.map { "Серия \(last.number) · \(Store.shared.teamNames[$0] ?? "любимая озвучка")" }
                found.append(FreshForMe(anime: u.anime, unwatched: unwatched.count, update: u, caption: caption))
            }
        }
        log("Лента: новые серии в «Смотрю» — \(found.count) из \(candidates.count)")
        if found != fresh { withAnimation { fresh = found } }
    }

    /// The unwatched episodes already out in the favourite dub. Dubs come
    /// out in order, so it looks from the newest back until one has it.
    private static func inFavoriteDub(_ unwatched: [Episode], team: Int, title: String) async -> [Episode] {
        for (k, ep) in unwatched.enumerated().reversed().prefix(6) {
            guard let r = try? await API.shared.episode(ep.id) else { continue }
            Store.shared.rememberTeams(r.translations)
            if r.translations.contains(where: { $0.teamId == team }) {
                return Array(unwatched[...k])
            }
        }
        // More than six unwatched: the older ones are taken to be out.
        if unwatched.count > 6 { return Array(unwatched.dropLast(6)) }
        log("Лента: «\(title)» — в любимой озвучке новых серий пока нет")
        return []
    }
}

/// The feed as it was last time, so the app opens on covers, not on
/// placeholders, while the fresh rows load.
enum FeedCache {
    private struct Saved: Codable {
        var rows: [String: [Anime]]
        var collections: [FeedCollection]?
        var updates: [LatestUpdate]?
        var heroes: [FeedHero]?
        var airing: [Anime]?
    }

    private static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("feed.json")
    }

    static let saved: (rows: [API.Sort: [Anime]], collections: [FeedCollection]?,
                       updates: [LatestUpdate]?, heroes: [FeedHero]?, airing: [Anime]?)? = {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        var rows: [API.Sort: [Anime]] = [:]
        for (k, v) in s.rows { if let sort = API.Sort(rawValue: k) { rows[sort] = v } }
        return (rows, s.collections, s.updates, s.heroes, s.airing)
    }()

    static func save(rows: [API.Sort: [Anime]], collections: [FeedCollection]?,
                     updates: [LatestUpdate]?, heroes: [FeedHero], airing: [Anime]?) {
        let s = Saved(rows: Dictionary(uniqueKeysWithValues: rows.map { ($0.key.rawValue, $0.value) }),
                      collections: collections?.isEmpty == true ? nil : collections,
                      updates: updates?.isEmpty == true ? nil : updates,
                      heroes: heroes.isEmpty ? nil : heroes,
                      airing: airing)
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: url, options: .atomic) }
    }
}

/// A collection's card: three covers fanned out, the name and the count.
private struct CollectionCard: View {
    let collection: FeedCollection

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemBackground))
                ForEach(Array(collection.covers.prefix(3).enumerated()), id: \.offset) { i, url in
                    CoverView(url: url)
                        .frame(width: 84, height: 116)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                        .offset(x: 14 + CGFloat(i) * 72)
                        .zIndex(Double(3 - i))
                }
                if collection.covers.isEmpty {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: 250, height: 140)
            Text(collection.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let n = collection.count {
                Text(Self.titles(n))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 250, alignment: .leading)
    }

    static func titles(_ n: Int) -> String {
        let d = n % 10, h = n % 100
        if d == 1 && h != 11 { return "\(n) тайтл" }
        if (2...4).contains(d) && !(12...14).contains(h) { return "\(n) тайтла" }
        return "\(n) тайтлов"
    }
}
