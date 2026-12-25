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
    /// The «Смотрю» list on the site.
    @State private var watching: [Anime] = []
    /// When the next episode airs, by Kiku, per title.
    @State private var nextAir: [String: NextAir] = [:]
    /// Titles whose day was asked of Kiku since the feed was last pulled.
    @State private var askedAir = Set<String>()
    @State private var pulled = false
    /// The site didn't answer the last time.
    @State private var silent = false
    /// «Смотрю» titles not begun yet: how many episodes are out, and of how many.
    @State private var notStarted: [String: (out: Int, total: Int?)] = [:]
    /// «Смотрю» titles with nothing new: where they stand.
    @State private var standing: [String: String] = [:]
    /// «Смотрю» titles seen up to the newest episode, or nearly: only these
    /// wait for the next one, «СКОРО».
    @State private var caughtUp = Set<String>()
    /// Which count of where the titles stand is the latest.
    @State private var standingRun = 0
    /// Shown from the last launch until the fresh rows come.
    @State private var loaded: Set<API.Sort> = []
    @State private var loadedUpdates = false
    @AppStorage(Prefs.Key.feedAdult) private var adult = true
    /// Chinese and other non-Japanese titles, kept out of the feed.
    @State private var notAnime: Set<String> = NotAnime.slugs
    private var store = Store.shared
    private var auth = Auth.shared

    private static let sorts: [API.Sort] = [.views]

    /// Titles watched lately, newest first: the «Продолжить просмотр» row.
    private var continuing: [HistoryEntry] {
        let since = Date().addingTimeInterval(-60 * 86_400)
        return Array(store.history.filter { $0.updated > since && store.isShownToContinue($0) }.prefix(12))
    }

    var body: some View {
        NavigationStack(path: TabRouter.shared.path(.feed)) {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if !heroes.isEmpty {
                            FeedHeroCarousel(items: heroes.filter { allowed($0.anime) }, namespace: ns)
                        }
                        if !continuing.isEmpty {
                            section("Продолжить просмотр") { ContinueWatchingRow(entries: continuing) }
                        }
                        if !watchItems.isEmpty {
                            section("Смотрю") { watchRow }
                        }
                        seasonRow
                        row(.views)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                }
                .tabBarRoom()
                .refreshable {
                    await ProgressSync.shared.pull()
                    loaded = []
                    loadedUpdates = false
                    askedAir = []
                    pulled = true
                    await loadAll()
                }
                .updateOffered()
                .overlay(alignment: .top) {
                    TopFadeBar(color: Color(uiColor: .systemBackground), height: 10)
                }
            }
            .tabTitle("Лента")
            .logsScreen("Лента")
            .animeDestinations(ns)
            .navigationDestination(for: FeedCollection.self) { c in
                AnimeGridScreen(title: c.name, namespace: ns) { page in
                    guard page == 1 else { return ([], false) }
                    return (try await API.shared.collection(c.id), false)
                }
                .navigationBarShown()
            }
        }
        .task { await loadAll() }
        .renewsWhenSiteAnswers(silent) { await loadAll() }
        // A title begun or made not begun again elsewhere: «Смотрю» follows.
        .onChange(of: store.history.count) { _, _ in
            Task { await SitePriority.background { await loadNotStarted() } }
        }
        // Marks from another device: «N новых» counts them.
        .onChange(of: store.marksTaken) { _, _ in
            Task { await SitePriority.background { await loadFresh(); await loadNotStarted() } }
        }
    }

    // MARK: Rows

    /// 18+ titles stay out of the public rows when the setting is off;
    /// the user's own «Смотрю» keeps them.
    private func allowed(_ a: Anime) -> Bool {
        !notAnime.contains(a.slug) && (adult || !(a.ageRestriction ?? "").contains("18"))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title)
                .padding(.horizontal, 16)
            content()
        }
    }

    private func header<V: Hashable>(_ title: String, value: V) -> some View {
        NavigationLink(value: value) {
            SectionHeader(title) { AllLink() }
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// «Смотрю»: titles with new episodes first («НОВАЯ»), then the airing
    /// ones by the day their next episode comes. Empty: no row at all.
    private var watchItems: [(anime: Anime, fresh: FreshForMe?, next: NextAir?)] {
        let nextAir = coming.filter { caughtUp.contains($0.key) }
        let freshBySlug = Dictionary(fresh.map { ($0.anime.slug, $0) }, uniquingKeysWith: { a, _ in a })
        let withNew = fresh.map { (anime: $0.anime, fresh: Optional($0), next: nextAir[$0.anime.slug]) }
        let coming = watching
            .filter { freshBySlug[$0.slug] == nil && nextAir[$0.slug] != nil }
            .map { (anime: $0, fresh: FreshForMe?.none, next: nextAir[$0.slug]) }
            .sorted { ($0.next?.at ?? .distantFuture) < ($1.next?.at ?? .distantFuture) }
        // The rest of the list too: out in full, or with no day known.
        let rest = watching
            .filter { freshBySlug[$0.slug] == nil && nextAir[$0.slug] == nil }
            .map { (anime: $0, fresh: FreshForMe?.none, next: NextAir?.none) }
        return withNew + coming + rest
    }

    /// The days still ahead: an episode that is out, or whose time has
    /// passed, is not coming any more.
    private var coming: [String: NextAir] {
        let newest = Dictionary((updates ?? []).map { ($0.anime.slug, $0.episode) }, uniquingKeysWith: { a, _ in a })
        return nextAir.filter { UpcomingRule.isComing($0.value, newest: newest[$0.key]) }
    }

    private var watchRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(watchItems, id: \.anime.slug) { item in
                    // Out already: green «НОВАЯ»; only announced: violet «СКОРО».
                    // Not begun: no tag, how many are out.
                    let begun = notStarted[item.anime.slug]
                    let quiet = item.fresh == nil && item.next == nil
                    let flag: String? = begun != nil || quiet ? nil : item.fresh.map { f in
                        f.unwatched == 1 ? "НОВАЯ" : "\(f.unwatched) \(FeedText.plural(f.unwatched, "НОВАЯ", "НОВЫЕ", "НОВЫХ"))"
                    } ?? "СКОРО"
                    CaptionedCover(anime: item.anime, namespace: ns,
                                   caption: begun.map { b in
                                       b.total.map { $0 == b.out ? "\(b.out) эп." : "вышло \(b.out)/\($0) эп." } ?? "вышло \(b.out) эп."
                                   } ?? (quiet ? standing[item.anime.slug] : watchCaption(item.fresh, item.next)),
                                   badge: FeedText.stars(item.anime.rating), flag: flag,
                                   flagColor: item.fresh == nil ? .accentColor : .fresh)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    /// «сер. 11 · AniDUB» for a new one, «сер. 24 · след. завтра» for a coming one.
    private func watchCaption(_ f: FreshForMe?, _ n: NextAir?) -> String? {
        var parts: [String] = []
        if let f {
            parts.append(f.caption ?? (["\(f.update.episode) эп."] + [f.update.at.map(FeedText.ago)].compactMap { $0 }).joined(separator: " · "))
        } else if let n {
            // The one coming next and its day: «12 эп. · сегодня».
            if let num = n.number { parts.append("\(num) эп.") }
            parts.append(FeedText.shortDay(n.at))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Airing titles of the current season, most watched first.
    private var seasonTitles: [Anime]? {
        guard let airing else { return nil }
        // Started in the last half year: this season and a long one from the last.
        let since = Date().addingTimeInterval(-200 * 86_400)
        let recent = airing.filter { a in
            guard let d = a.year.flatMap(FeedText.startDate) else { return false }
            return d >= since
        }
        return FeedText.withoutRepeats(recent.count >= 4 ? recent : airing)
    }

    private var seasonRow: some View {
        let nextAir = coming
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Онгоинги сезона")
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if let list = seasonTitles {
                        ForEach(list.filter(allowed)) { a in
                            CaptionedCover(anime: a, namespace: ns,
                                           caption: nextAir[a.slug].map { watchCaption(nil, $0) ?? "" } ?? a.type,
                                           badge: FeedText.stars(a.rating))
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
        VStack(alignment: .leading, spacing: 12) {
            header(sort == .views ? "Топ просмотров" : sort.title, value: CatalogRoute(sort: sort))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if let items = rows[sort] {
                        ForEach(Array(FeedText.withoutRepeats(items).filter(allowed).enumerated()), id: \.element.slug) { i, anime in
                            switch sort {
                            case .views:
                                // A ranking: the place in big numbers beside the cover.
                                // Level with the cover's foot, not the title's.
                                HStack(alignment: .top, spacing: -4) {
                                    if i < 10 {
                                        Text("\(i + 1)")
                                            .font(.system(size: 64, weight: .heavy))
                                            .foregroundStyle(.secondary.opacity(0.5))
                                            .frame(height: CaptionedCover.width * 1.5, alignment: .bottom)
                                            .offset(y: 10)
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
            RoundedRectangle(cornerRadius: Radius.cover, style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))
                .frame(width: CaptionedCover.width, height: CaptionedCover.width * 1.5)
        }
    }

    // MARK: Loading

    /// Two at once: «Новые серии» beside the other rows, which load one
    /// after another. Four parallel requests at launch once left the later
    /// rows waiting forever; the site's queue now keeps it to its limit.
    private func loadAll() async {
        silent = false
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                if !loadedUpdates { await loadUpdates() }
            }
            group.addTask { @MainActor in
                await loadAiring()
                for sort in Self.sorts where !loaded.contains(sort) {
                    await load(sort)
                    // Silent: the rest waits until it answers.
                    if Task.isCancelled || silent { return }
                }
            }
        }
        if Task.isCancelled || silent { return }
        FeedCache.save(rows: rows, collections: nil, updates: updates, heroes: heroes, airing: airing)
        // Little signs on the covers: they give way to what the user opens.
        await SitePriority.background {
            await loadFresh()
            await loadNextAir()
            await loadNotStarted()
        }
        if Task.isCancelled { return }
        API.shared.tellCount()
    }

    /// A title in «Смотрю» not begun (nothing watched here; on the site at
    /// most the very start of the first episode) gets no «СКОРО» and no
    /// day: «вышло 11/26 эп.» instead. Nor does one far behind what is out:
    /// it shows where it stands, «серия 768 из 1180», as one with nothing
    /// coming does.
    private func loadNotStarted() async {
        standingRun += 1
        let run = standingRun
        let items = watchItems
        let quiet = Set(items.filter { $0.fresh == nil }.map(\.anime.slug))
        let titles = items.map(\.anime).filter { Store.shared.lastEntry($0.slug) == nil || quiet.contains($0.slug) }
        enum Found { case notBegun(Int, Int?), standing(String, caughtUp: Bool) }
        var found: [String: Found] = [:]
        for chunk in stride(from: 0, to: titles.count, by: 4).map({ Array(titles[$0..<min($0 + 4, titles.count)]) }) {
            let got = await withTaskGroup(of: (String, Found)?.self) { group in
                for a in chunk {
                    group.addTask { @MainActor in
                        guard let episodes = try? await API.shared.episodesUnlessChanged(a.slug), !episodes.isEmpty else { return nil }
                        // With syncing off the site's spot isn't followed.
                        var site: SiteBookmark?
                        if SiteSync.shared.enabled {
                            await SiteSync.shared.refreshIfStale(a.slug, within: 600)
                            site = SiteSync.shared.bookmarks[a.slug]
                        }
                        let begun = Store.shared.lastEntry(a.slug) != nil
                            || (site?.episodeId).map { $0 != episodes.first?.id || (site?.position ?? 0) >= 5 } ?? false
                        if !begun {
                            var total = SiteSync.shared.listed[a.slug]?.total
                            if total == nil { total = await API.shared.plannedEpisodes(a.slug) }
                            return (a.slug, .notBegun(episodes.count, total))
                        }
                        guard quiet.contains(a.slug),
                              let r = SiteSync.shared.resumePoint(slug: a.slug, episodes: episodes),
                              let i = episodes.firstIndex(where: { $0.id == r.episode.id }) else { return nil }
                        let line = SiteSync.shared.watchedLine(slug: a.slug, episodes: episodes)
                        let done = i == episodes.count - 1 && r.position < 1
                            && (SiteSync.shared.isWatched(episodes[i], line: line) || Store.shared.progress[episodes[i].id]?.watched == true)
                        return (a.slug, .standing(done ? "всё просмотрено" : "серия \(i + 1) из \(episodes.count)",
                                                  caughtUp: UpcomingRule.caughtUp(at: i, of: episodes.count)))
                    }
                }
                var out: [(String, Found)] = []
                for await r in group { if let r { out.append(r) } }
                return out
            }
            if Task.isCancelled { return }
            for (k, v) in got { found[k] = v }
        }
        var begunNot: [String: (out: Int, total: Int?)] = [:]
        var stand: [String: String] = [:]
        var upToDate = Set<String>()
        for (k, v) in found {
            switch v {
            case .notBegun(let out, let total): begunNot[k] = (out, total)
            case .standing(let c, let up):
                stand[k] = c
                if up { upToDate.insert(k) }
            }
        }
        // One begun later knows the list better, even if it ended first.
        guard run == standingRun else { return }
        if !begunNot.isEmpty { log("Лента: в «Смотрю» не начаты — \(begunNot.count)") }
        withAnimation {
            notStarted = begunNot
            standing = stand
            caughtUp = upToDate
        }
    }

    private func load(_ sort: API.Sort) async {
        errors[sort] = nil
        for attempt in 1...2 {
            do {
                let items = try await API.shared.catalog(page: 1, query: nil, sort: sort).items
                let foreign = await NotAnime.check(items, ids: await API.shared.anilistIds(sort: sort))
                if foreign != notAnime { withAnimation { notAnime = foreign } }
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
                let quiet = SiteWatch.isSilence(error)
                if quiet { silent = true }
                if attempt == 2 || quiet, rows[sort] == nil { errors[sort] = error.localizedDescription }
                // Asked twice already: the rest is for later.
                if quiet { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// The site's latest updates, two pages: each title with the episode that came.
    private func loadUpdates() async {
        var all: [LatestUpdate] = []
        for page in 1...3 {
            do {
                let list = try await API.shared.latestUpdates(page: page)
                all += list.filter { u in !all.contains { $0.id == u.id } }
            } catch {
                if page == 1, SiteWatch.isSilence(error) { silent = true }
                break
            }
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
        let foreign = await NotAnime.check(list, ids: await API.shared.anilistIds(sort: .views, airing: true))
        if foreign != notAnime { withAnimation { notAnime = foreign } }
        // The fresh list: equal titles in the old one may lack AniList ids.
        withAnimation { airing = list }
        await SitePriority.background { await loadHeroes(from: list) }
    }

    /// The cards on top: the first airing titles with their wide backgrounds.
    private func loadHeroes(from list: [Anime]) async {
        let picks = Array(FeedText.withoutRepeats(list).filter { !notAnime.contains($0.slug) }.prefix(16))
        // Each with the site's background and its Shikimori id (= MyAnimeList's).
        let found = await withTaskGroup(of: (Int, FeedHero, String?)?.self) { group in
            for (i, a) in picks.enumerated() {
                group.addTask {
                    guard let d = await HeroInfo.get(a.slug) else { return nil }
                    return (i, FeedHero(anime: a, background: d.background, genres: d.genres), d.shikimoriId)
                }
            }
            var out: [(Int, FeedHero, String?)] = []
            for await r in group { if let r { out.append(r) } }
            return out.sorted { $0.0 < $1.0 }
        }
        // Titles with no AniList id in the list: their country by MyAnimeList id.
        let unknown = found.filter { $0.1.anime.anilistId == nil }
        if !unknown.isEmpty {
            let (_, byMal) = await WideArt.countries(malIds: unknown.compactMap { $0.2.flatMap(Int.init) })
            var seen: [String: String] = [:]
            for f in unknown { if let id = f.2.flatMap(Int.init), let c = byMal[id] { seen[f.1.anime.slug] = c } }
            NotAnime.note(seen)
            let foreign = NotAnime.slugs
            if foreign != notAnime { notAnime = foreign }
        }
        let kept = found.filter { !notAnime.contains($0.1.anime.slug) }
        var withArt = kept.map(\.1)
        // No background on the site: AniList's banner, else a Shikimori frame.
        let missing = withArt.indices.filter { withArt[$0].background == nil }
        if !missing.isEmpty {
            let mal = missing.compactMap { kept[$0].2.flatMap(Int.init) }
            let banners = await WideArt.banners(malIds: mal)
            for i in missing {
                let sid = kept[i].2
                var art = sid.flatMap(Int.init).flatMap { banners[$0] }
                if art == nil, let sid { art = await WideArt.screenshot(shikimoriId: sid) }
                if let art {
                    withArt[i] = FeedHero(anime: withArt[i].anime, background: art, genres: withArt[i].genres)
                }
            }
            log("Лента: задники для карусели — \(missing.filter { withArt[$0].background != nil }.count) из \(missing.count) найдены на AniList/Shikimori")
        }
        // By popularity; those with no wide picture anywhere go last.
        withArt = withArt.filter { $0.background != nil } + withArt.filter { $0.background == nil }
        let ten = Array(withArt.prefix(10))
        if !ten.isEmpty, ten != heroes { withAnimation { heroes = ten } }
    }

    /// Titles in «Смотрю» that got episodes the user hasn't watched yet.
    private func loadFresh() async {
        #if DEBUG
        // UI tests: «Смотрю» is what airs now, «Ван-Пис» stopped on the
        // episode given and the rest on their newest, or some before it.
        let stop = UserDefaults.standard.integer(forKey: "UITestWatching")
        let back = UserDefaults.standard.integer(forKey: "UITestBehind")
        if stop > 0 {
            for a in airing ?? [] {
                guard let all = try? await API.shared.episodes(a.slug), !all.isEmpty else { continue }
                let i = a.slug.hasSuffix("one-piece-anime") ? stop - 1 : all.count - 1 - back
                Store.shared.stand(a, on: all[min(max(i, 0), all.count - 1)], of: all)
                if !watching.contains(a) { watching.append(a) }
            }
            await markFresh(watching)
            return
        }
        #endif
        guard let userId = auth.userId else { return }
        var watching: [Anime] = []
        for page in 1...3 {
            guard let r = try? await API.shared.bookmarks(userId: userId, folder: SiteSync.watchingFolder, page: page) else { break }
            watching += r.items
            if !r.hasNext { break }
        }
        if !watching.isEmpty { self.watching = watching }
        await markFresh(watching)
    }

    /// «НОВАЯ» in «Смотрю»: only for titles watched up to what is out, or
    /// nearly. «413 НОВЫХ» says nothing; such a title shows where it stands.
    private func markFresh(_ watching: [Anime]) async {
        guard let updates, !updates.isEmpty else { return }
        let mine = Set(watching.map(\.slug))
        let candidates = updates.filter { mine.contains($0.anime.slug) }
        var found: [FreshForMe] = []
        for u in candidates {
            await SiteSync.shared.refreshIfStale(u.anime.slug, within: 600)
            await SiteSync.shared.settled(u.anime.slug)
            guard let episodes = try? await API.shared.episodesUnlessChanged(u.anime.slug),
                  let resume = SiteSync.shared.resumePoint(slug: u.anime.slug, episodes: episodes),
                  let i = episodes.firstIndex(where: { $0.id == resume.episode.id }) else { continue }
            let line = SiteSync.shared.watchedLine(slug: u.anime.slug, episodes: episodes)
            var unwatched = Array(episodes[i...].filter { !SiteSync.shared.isWatched($0, line: line) })
            let favorite = Prefs.favoriteDub(for: u.anime.slug)
            if let team = favorite {
                unwatched = await Self.inFavoriteDub(unwatched, team: team, title: u.anime.title)
            }
            // Counted in the favourite dub: it may be behind the others.
            if let last = unwatched.last, UpcomingRule.caughtUp(at: 0, of: unwatched.count) {
                let caption = favorite.map { "\(last.number) эп. · \(Store.shared.teamNames[$0] ?? "любимая озвучка")" }
                found.append(FreshForMe(anime: u.anime, unwatched: unwatched.count, update: u, caption: caption))
            }
        }
        log("Лента: новые серии в «Смотрю» — \(found.count) из \(candidates.count)")
        if found != fresh { withAnimation { fresh = found } }
    }

    /// Next episode days from Kiku: for «Смотрю» titles still airing and the
    /// season's first titles, a few at a time.
    private func loadNextAir() async {
        guard KikuSync.shared.knowsDates else { return }
        let coming = coming
        let airingWatched = watching.filter { a in
            let s = (a.status ?? "").lowercased()
            return s.contains("онгоинг") || s.contains("анонс") || fresh.contains { $0.anime.slug == a.slug }
        }
        let season = Array((seasonTitles ?? []).prefix(15))
        var queue: [Anime] = []
        for a in airingWatched + season where !queue.contains(where: { $0.slug == a.slug }) 
            && (coming[a.slug] == nil || !askedAir.contains(a.slug)) {
            queue.append(a)
        }
        let anew = pulled
        pulled = false
        for chunk in stride(from: 0, to: queue.count, by: 4).map({ Array(queue[$0..<min($0 + 4, queue.count)]) }) {
            let got = await withTaskGroup(of: (String, NextAir)?.self) { group in
                for a in chunk {
                    group.addTask {
                        guard let n = await KikuSync.shared.nextEpisodeToday(for: a, anew: anew) else { return nil }
                        return (a.slug, NextAir(at: n.at, number: n.number))
                    }
                }
                var out: [(String, NextAir)] = []
                for await r in group { if let r { out.append(r) } }
                return out
            }
            if Task.isCancelled { return }
            askedAir.formUnion(chunk.map(\.slug))
            if !got.isEmpty { withAnimation { for (k, v) in got { nextAir[k] = v } } }
        }
        log("Лента: дни следующих серий из Kiku — \(nextAir.count) из \(queue.count)")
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

/// What the cards on top need from a title's page, kept for a week: sixteen
/// pages read at every launch were a sixth of what the site allows a minute.
actor HeroInfo {
    struct Info: Codable {
        var background: URL?
        var genres: [String]
        var shikimoriId: String?
        var at: Date
    }
    private static let shared = HeroInfo()
    private let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("heroes.json")
    private var items: [String: Info]

    private init() {
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Info].self, from: $0) } ?? [:]
        items = saved.filter { Date().timeIntervalSince($0.value.at) < 7 * 86_400 }
    }

    static func get(_ slug: String) async -> Info? {
        if let known = await shared.items[slug] { return known }
        guard let d = try? await API.shared.details(slug) else { return nil }
        let info = Info(background: d.background, genres: d.genres, shikimoriId: d.shikimoriId, at: Date())
        await shared.keep(slug, info)
        return info
    }

    private func keep(_ slug: String, _ info: Info) {
        items[slug] = info
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: file, options: .atomic) }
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
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemBackground))
                ForEach(Array(collection.covers.prefix(3).enumerated()), id: \.offset) { i, url in
                    CoverView(url: url)
                        .frame(width: 84, height: 116)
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
                .font(.cardTitle)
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
