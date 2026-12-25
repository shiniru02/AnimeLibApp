import SwiftUI

// MARK: Data

/// A title with a freshly added episode, from the site's «latest updates».
struct LatestUpdate: Codable, Hashable, Identifiable {
    let anime: Anime
    /// The newest episode's number, as the site writes it.
    let episode: String
    let at: Date?
    var id: String { anime.slug }

    init?(_ j: JSON) {
        guard let anime = Anime(j) else { return nil }
        self.anime = anime
        let items = j["metadata"]["latest_items"]["items"].array
        let newest = items.max { a, b in
            (Double(a["number"].string ?? "") ?? 0) < (Double(b["number"].string ?? "") ?? 0)
        }
        guard let number = newest?["number"].string else { return nil }
        episode = number
        at = (j["last_item_at"].string ?? newest?["created_at"].string).flatMap(Self.date)
    }

    private static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    /// «Серия 10 · 2 ч назад».
    var caption: String {
        let when = at.map { FeedText.ago($0) }
        return (["Серия \(episode)"] + [when].compactMap { $0 }).joined(separator: " · ")
    }
}

/// A big card on top of the feed: a popular title airing now.
struct FeedHero: Codable, Hashable, Identifiable {
    let anime: Anime
    let background: URL?
    let genres: [String]
    var id: String { anime.slug }
}

/// A title from «Смотрю» with episodes not watched yet.
/// When a title's next episode comes out, by Kiku.
struct NextAir: Hashable {
    let at: Date
    let number: Int?
}

struct FreshForMe: Hashable, Identifiable {
    let anime: Anime
    let unwatched: Int
    let update: LatestUpdate
    /// With a favourite dub: its newest episode, which may be behind the site's.
    var caption: String? = nil
    var id: String { anime.slug }
}

enum FeedText {
    static func ago(_ date: Date) -> String {
        let s = Date().timeIntervalSince(date)
        if s < 120 { return "только что" }
        if s < 3600 { return "\(Int(s / 60)) мин назад" }
        if s < 86_400 { return "\(Int(s / 3600)) ч назад" }
        if Calendar.current.isDateInYesterday(date) { return "вчера" }
        let days = Int(s / 86_400)
        if days < 7 { return "\(days) \(plural(days, "день", "дня", "дней")) назад" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM"
        return f.string(from: date)
    }

    /// «★ 9.2»; none for a title nobody rated yet.
    static func stars(_ rating: String?) -> String? {
        guard let r = rating, let v = Double(r), v > 0 else { return nil }
        return "★ \(r)"
    }

    /// «03 октября 2026 г.» or «2026» as a date.
    static func startDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM yyyy"
        let clean = s.replacingOccurrences(of: " г.", with: "").trimmingCharacters(in: .whitespaces)
        if let d = f.date(from: clean) { return d }
        guard let r = s.range(of: #"\d{4}"#, options: .regularExpression), let y = Int(s[r]) else { return nil }
        return Calendar.current.date(from: DateComponents(year: y, month: 1, day: 1))
    }

    /// «сегодня», «завтра», «пт», «23 дек».
    static func shortDay(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "сегодня" }
        if cal.isDateInTomorrow(d) { return "завтра" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: d)).day ?? 99
        f.dateFormat = (0...6).contains(days) ? "EE" : "d MMM"
        return f.string(from: d).lowercased()
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return few }
        return many
    }

    /// The same show's seasons and parts share a name: «Монолог фармацевта 2»,
    /// «Титосэ… Часть 2», «Поднятие уровня 2: …». Rows keep only the first.
    static func family(_ a: Anime) -> String {
        var t = a.title.lowercased()
        if let i = t.firstIndex(of: ":"), t.distance(from: t.startIndex, to: i) >= 6 { t = String(t[..<i]) }
        t = t.replacingOccurrences(of: #"[\s\.,\-]*(\d+(-?(й|я|ой|ый))?\s*)?(сезон|часть|season|part|cour)\s*\d*\s*$"#,
                                   with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+(\d+|ii|iii|iv)\s*$"#, with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func withoutRepeats(_ list: [Anime]) -> [Anime] {
        var seen = Set<String>()
        return list.filter { seen.insert(family($0)).inserted }
    }
}

// MARK: Hero

struct FeedHeroCarousel: View {
    let items: [FeedHero]
    let namespace: Namespace.ID
    @State private var width: CGFloat = 390
    @State private var current: String?

    @Environment(\.verticalSizeClass) private var vertical
    /// On a phone on its side the card is lower, so the floating tab bar
    /// never covers its rating and genres.
    private var height: CGFloat { min(max(width * 0.56, 210), vertical == .compact ? 240 : 340) }

    /// The cards with the last one again before the first and the first after
    /// the last: swiping past an end lands there, then jumps to the real one,
    /// so the cards go round.
    private var pages: [(tag: String, hero: FeedHero)] {
        guard items.count > 1, let first = items.first, let last = items.last else {
            return items.map { ($0.id, $0) }
        }
        return [("·head", last)] + items.map { ($0.id, $0) } + [("·tail", first)]
    }

    var body: some View {
        TabView(selection: $current) {
            ForEach(pages, id: \.tag) { p in
                NavigationLink(value: p.hero.anime) {
                    card(p.hero)
                }
                .buttonStyle(DarkOverlayButtonStyle())
                .padding(.horizontal, 16)
                .tag(Optional(p.tag))
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear { if current == nil || !pages.contains(where: { $0.tag == current }) { current = items.first?.id } }
        .onChange(of: items.map(\.id)) { _, ids in if !pages.contains(where: { $0.tag == current }) { current = ids.first } }
        .task(id: current) {
            // Past an end: once the page has settled, the real card in its place.
            if current == "·head" || current == "·tail" {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { current = current == "·head" ? items.last?.id : items.first?.id }
                return
            }
            // Turns by itself every 6 s; a swipe starts the count again.
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, items.count > 1 else { return }
            let i = pages.firstIndex { $0.tag == current } ?? 1
            withAnimation(.easeInOut(duration: 0.5)) { current = pages[min(i + 1, pages.count - 1)].tag }
        }
    }

    private func card(_ h: FeedHero) -> some View {
        // The picture fills a frame of its own size, never the other way round.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay {
                if let bg = h.background, !bg.absoluteString.contains("placeholders") {
                    RemoteImage(url: bg)
                } else {
                    // No wide picture: the cover, blurred behind itself.
                    RemoteImage(url: h.anime.cover)
                        .blur(radius: 24)
                        .overlay(Color.black.opacity(0.25))
                }
            }
            .overlay {
                LinearGradient(
                    stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.85), location: 1)],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .overlay(alignment: .bottomLeading) { info(h) }
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .contentShape(Rectangle())
    }

    private func info(_ h: FeedHero) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            CoverView(url: h.anime.cover ?? h.anime.thumb)
                .frame(width: height * 0.36)
                .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
            VStack(alignment: .leading, spacing: 4) {
                if let status = h.anime.status {
                    Text(status)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Text(h.anime.title)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                let facts = ([h.anime.rating.map { "★ \($0)" }] + h.genres.prefix(3).map { Optional($0) }).compactMap { $0 }
                if !facts.isEmpty {
                    Text(facts.joined(separator: " · "))
                        .font(.meta)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }
}

// MARK: Continue watching

struct ContinueWatchingRow: View {
    let entries: [HistoryEntry]
    /// Held down: «Убрать» is shown under this title's card.
    @State private var removing: String?
    /// For an episode seen to the end: the next one (nil: there is none yet,
    /// the card goes away).
    @State private var next: [Int: Episode?] = [:]

    /// Seen to the end, by the same rule as the title page and the player:
    /// from the ending's start, or the last seconds.
    private static func finished(_ e: HistoryEntry) -> Bool {
        if Store.shared.progress[e.episodeId]?.watched == true { return true }
        // Finished on another device: the site has it at its end.
        if let b = SiteSync.shared.bookmarks[e.slug], b.episodeId == e.episodeId,
           SiteSync.shared.isDone(b) { return true }
        if let p = Store.shared.progress[e.episodeId] { return p.finished }
        return WatchRule.isFinished(position: e.position, duration: e.duration)
    }

    /// The cards: finished episodes turn into the next one, or drop out.
    private var cards: [HistoryEntry] {
        entries.compactMap { e in
            guard Self.finished(e) else { return e }
            guard let found = next[e.episodeId] else { return e }   // still looking
            guard let ep = found else { return nil }
            var n = e
            n.episodeId = ep.id
            n.episodeLabel = "Серия \(ep.number)"
            n.position = 0
            n.duration = 0
            return n
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(cards) { e in
                    Button { if removing == nil { open(e) } } label: { card(e) }
                        .buttonStyle(DarkOverlayButtonStyle())
                        .simultaneousGesture(LongPressGesture().onEnded { _ in
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            removing = e.slug
                        })
                        .accessibilityIdentifier("continue.card")
                        .accessibilityAction(named: "Убрать") { remove(e) }
                        // Under the card; a system menu picks its side by itself.
                        .popover(isPresented: Binding(get: { removing == e.slug }, set: { if !$0 { removing = nil } }),
                                 arrowEdge: .top) {
                            Button { remove(e) } label: {
                                Label("Убрать", systemImage: "minus.circle")
                                    .padding(.horizontal, 20)
                                    .frame(height: 48)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .presentationCompactAdaptation(.popover)
                        }
                }
            }
            .padding(.horizontal, 16)
        }
        // Marking an episode watched looks for the next one at once.
        .task(id: entries.map { "\($0.episodeId)\(Self.finished($0))" } + ["\(Store.shared.marksTaken)"]) { await findNext() }
    }

    private func remove(_ e: HistoryEntry) {
        removing = nil
        log("«\(e.title)» убран из «Продолжить просмотр»")
        withAnimation { Store.shared.hideFromContinue(e.slug) }
    }

    private func findNext() async {
        for e in entries { SiteSync.shared.learnEnding(slug: e.slug, episodeId: e.episodeId) }
        for e in entries where Self.finished(e) {
            let episodes = await SitePriority.background { await SmartCache.shared.episodeList(e.slug) }
            guard let i = episodes.firstIndex(where: { $0.id == e.episodeId }) else { continue }
            // The next one not marked yet: the mark may come from another device.
            let following = episodes[(i + 1)...].first { Store.shared.progress[$0.id]?.watched != true }
            if next[e.episodeId] != .some(following) { withAnimation { next[e.episodeId] = .some(following) } }
        }
    }

    private func card(_ e: HistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            EpisodeThumb(episodeId: e.episodeId, fallback: URL.lib(e.cover))
                .frame(width: 250, height: 140)
                .overlay(alignment: .bottom) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.3))
                            Rectangle().fill(Color.accentColor).frame(width: g.size.width * e.fraction)
                        }
                    }
                    .frame(height: 3)
                }
                .overlay {
                    ZStack {
                        Circle().fill(.black.opacity(0.45)).frame(width: 44, height: 44)
                        if NowPlaying.shared.ask?.slug == e.slug {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "play.fill").font(.title3).foregroundStyle(.white)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            Text(e.title)
                .font(.cardTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(subtitle(e))
                .font(.meta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 250, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// A card that turned into the episode after the one seen to the end.
    private func isNext(_ e: HistoryEntry) -> Bool {
        e.duration == 0 && e.position == 0 && next.values.contains { $0?.id == e.episodeId }
    }

    private func subtitle(_ e: HistoryEntry) -> String {
        if isNext(e) { return "\(e.episodeLabel) · следующая" }
        if Self.finished(e) { return "\(e.episodeLabel) просмотрена" }
        let left = max(Int(((e.duration - e.position) / 60).rounded()), 1)
        return e.duration > 0 ? "\(e.episodeLabel) · осталось \(left) мин" : e.episodeLabel
    }

    /// Plays from where it stopped, as «Продолжить» on the title page does.
    private func open(_ e: HistoryEntry) {
        guard NowPlaying.shared.ask == nil else { return }
        // On the phone, as far as is known here: it starts at once.
        let known = SmartCache.shared.knownEpisodes(e.slug)
        if let start = start(e, in: known), DownloadManager.shared.local(start.id) != nil || SmartCache.shared.onPhone(start.id) != nil {
            return NowPlaying.shared.openFromPhone(anime: e.anime, episodes: known, start: start, continues: true)
        }
        let ask = NowPlaying.shared.beginAsk(e.slug)
        Task {
            defer { NowPlaying.shared.endAsk(ask) }
            async let site: Void = SiteSync.shared.refreshIfStale(e.slug)
            async let shared: Void = ProgressSync.shared.pull(maxAge: 10)
            // Without internet: the list kept with what is on the phone.
            let episodes = await SmartCache.shared.episodeList(e.slug)
            guard !episodes.isEmpty else { return }
            await site
            await shared
            guard NowPlaying.shared.ask == ask else { return }
            NowPlaying.shared.open(anime: e.anime, episodes: episodes, start: start(e, in: episodes) ?? episodes[0])
        }
    }

    /// The episode a card plays.
    private func start(_ e: HistoryEntry, in episodes: [Episode]) -> Episode? {
        // A card that turned into the next episode starts that one.
        (isNext(e) ? episodes.first { $0.id == e.episodeId } : nil)
            ?? SiteSync.shared.resumePoint(slug: e.slug, episodes: episodes)?.episode
            ?? episodes.first { $0.id == e.episodeId }
    }
}

// MARK: Poster rows with a caption

/// A cover with a line under it («Серия 10 · 2 ч назад», «TV · 2026»).
struct CaptionedCover: View {
    let anime: Anime
    let namespace: Namespace.ID
    var caption: String?
    var badge: String?
    /// A tag on the cover's top left: «НОВАЯ», «СКОРО».
    var flag: String?
    var flagColor: Color = .fresh

    static let width: CGFloat = 118

    var body: some View {
        AnimeLink(anime: anime, namespace: namespace, badge: badge,
                  flag: flag, flagColor: flagColor, caption: caption)
            .frame(width: Self.width, alignment: .leading)
    }
}
