import SwiftUI

// MARK: - Other seasons

struct RelatedTitle: Identifiable, Hashable, Codable {
    let label: String
    let anime: Anime
    var isCurrent = false
    /// In the line of seasons (prequel → sequel), not a side title.
    var inChain = false
    /// Where a film or special stands: after which season.
    var afterSeason = 0
    /// Shown for the order, but not on AnimeLib: nothing to open.
    var onLib = true
    /// The order came from Kiku, not from AnimeLib's own links.
    var fromKiku = false
    /// Kiku's poster, for titles AnimeLib has none for.
    var poster: URL?
    var id: String { anime.slug }
}

private struct RelationLink {
    enum Kind { case prequel, sequel, other }
    let kind: Kind
    let label: String
    let anime: Anime
}

extension API {
    /// Sequels, prequels and the like: GET /anime/{slug}/relations.
    fileprivate func relationLinks(_ slug: String) async throws -> [RelationLink] {
        let d = try await call("/anime/\(slug)/relations").data
        // A title also marked "Одна вселенная" is another series in the same world
        // (Soul Eater is marked as the sequel of Fire Force), not the next season.
        let sameWorld = Set(d.array.compactMap { r -> String? in
            r["related_type"]["id"].int == 12 || r["related_type"]["label"].string == "Одна вселенная"
                ? Anime(r["media"])?.slug : nil
        })
        var seen = Set<String>()
        let links = d.array.compactMap { r -> RelationLink? in
            let m = r["media"]
            let isAnime = m["model"].string == "anime" || m["site"].int == Config.siteId
            guard isAnime, let anime = Anime(m), anime.slug != slug else { return nil }
            let label = r["related_type"]["label"].string ?? ""
            let id = r["related_type"]["id"].int
            // The site sends some links twice.
            guard seen.insert("\(label)|\(anime.slug)").inserted else { return nil }
            var kind: RelationLink.Kind = id == 3 || label == "Предыстория" ? .prequel
                : id == 4 || label == "Продолжение" ? .sequel : .other
            if sameWorld.contains(anime.slug) { kind = .other }
            return RelationLink(kind: kind, label: label, anime: anime)
        }
        // One card per title: the site may link the same one several ways.
        var shown = Set<String>()
        return links.sorted { ($0.label == "Одна вселенная" ? 0 : 1) < ($1.label == "Одна вселенная" ? 0 : 1) }
            .filter { $0.kind != .other || shown.insert($0.anime.slug).inserted }
    }

    /// Every season of the franchise in order, with this title among them,
    /// then the other related titles (films, spin-offs). The site itself only
    /// links each season to the one before and after it, so the chain is
    /// walked step by step through those links.
    func franchise(of anime: Anime) async throws -> [RelatedTitle] {
        if let cached = await FranchiseCache.shared.get(anime.slug) { return cached }
        // The title page starts it already; the player waits for that one.
        if let running = await FranchiseCache.shared.running(anime.slug) { return try await running.value }
        let task = Task { try await self.walkFranchise(anime) }
        await FranchiseCache.shared.setRunning(anime.slug, task)
        defer { Task { await FranchiseCache.shared.setRunning(anime.slug, nil) } }
        return try await task.value
    }

    /// Starts finding the seasons in the background, for the player.
    func warmFranchise(_ anime: Anime) {
        Task(priority: .utility) { _ = try? await SitePriority.background { try await self.franchise(of: anime) } }
    }

    private func walkFranchise(_ anime: Anime) async throws -> [RelatedTitle] {
        if let kiku = await kikuFranchise(anime) {
            await FranchiseCache.shared.set(anime.slug, kiku)
            return kiku
        }
        var place: [String: Int] = [anime.slug: 0]
        var titles: [String: Anime] = [anime.slug: anime]
        var others: [RelatedTitle] = []
        var frontier = [anime.slug]
        var first = true

        while !frontier.isEmpty, titles.count < 30 {
            let batch = frontier
            frontier = []
            var found: [(String, [RelationLink])] = []
            if first {
                found = [(anime.slug, try await relationLinks(anime.slug))]
                first = false
            } else {
                found = await withTaskGroup(of: (String, [RelationLink]).self) { group in
                    for slug in batch {
                        group.addTask { (slug, (try? await self.relationLinks(slug)) ?? []) }
                    }
                    var out: [(String, [RelationLink])] = []
                    for await r in group { out.append(r) }
                    return out
                }
            }
            for (slug, links) in found {
                guard let at = place[slug] else { continue }
                for l in links {
                    switch l.kind {
                    case .prequel, .sequel:
                        guard place[l.anime.slug] == nil else { continue }
                        place[l.anime.slug] = at + (l.kind == .sequel ? 1 : -1)
                        titles[l.anime.slug] = l.anime
                        frontier.append(l.anime.slug)
                    case .other:
                        if slug == anime.slug { others.append(RelatedTitle(label: l.label, anime: l.anime)) }
                    }
                }
            }
        }

        let chain = titles.values.sorted {
            let a = place[$0.slug] ?? 0, b = place[$1.slug] ?? 0
            return a != b ? a < b : ($0.year ?? "") < ($1.year ?? "")
        }
        var season = 0
        var result = chain.map { a -> RelatedTitle in
            var label = a.type ?? ""
            if a.type == "TV Сериал" {
                season += 1
                label = "Сезон \(season)"
            }
            return RelatedTitle(label: label, anime: a, isCurrent: a.slug == anime.slug,
                                inChain: true, afterSeason: a.type == "TV Сериал" ? 0 : season)
        }
        if result.count == 1 { result = [] }
        result += others.filter { titles[$0.anime.slug] == nil }
        log("Сезоны \(anime.slug): в цепочке \(chain.count), другое связанное \(others.count)")
        await FranchiseCache.shared.set(anime.slug, result)
        return result
    }
}

extension API {
    /// The order from Kiku, each title matched to AnimeLib by its Shikimori id.
    /// Nil when Kiku doesn't know the title: AnimeLib's own links are used then.
    fileprivate func kikuFranchise(_ anime: Anime) async -> [RelatedTitle]? {
        guard let sid = await kikuTitleMeta(anime.slug)?.shikimoriId else { return nil }
        let k: KikuFranchise.Answer
        do { k = try await KikuFranchise.related(shikimori: sid) } catch {
            log("Сезоны \(anime.slug): Kiku не ответил (\(error.localizedDescription))")
            return nil
        }
        guard k.watchOrder.count > 1 || !k.franchise.isEmpty else { return nil }

        // AnimeLib's search answers with each title's Shikimori link: one
        // search by the series' name finds most of the franchise.
        var bySid: [String: Anime] = [sid: anime]
        func search(_ q: String) async -> [(String, Anime)] {
            guard let json = try? await call("/anime", query: [("q", q)]) else { return [] }
            return json["data"].array.compactMap { e in
                guard let a = Anime(e), let s = AnimeDetails.extractShikimoriId(e["shikimori_href"].string) else { return nil }
                return (s, a)
            }
        }
        let base = k.watchOrder.first(where: \.current)?.original ?? anime.engName ?? anime.name
        for (s, a) in await search(base) where bySid[s] == nil { bySid[s] = a }
        let wanted = (k.watchOrder + k.franchise).filter { $0.shikimori != nil && bySid[$0.shikimori!] == nil }
        let names = Array(Set(wanted.map(\.original))).prefix(12)
        let found = await withTaskGroup(of: [(String, Anime)].self) { group in
            for n in names { group.addTask { await search(n) } }
            var out: [(String, Anime)] = []
            for await r in group { out += r }
            return out
        }
        for (s, a) in found where bySid[s] == nil { bySid[s] = a }

        func lib(_ it: KikuFranchise.Item) -> Anime? {
            if it.current { return anime }
            return it.shikimori.flatMap { bySid[$0] }
        }
        var season = 0
        var result = k.watchOrder.map { it -> RelatedTitle in
            var label = it.formatLabel
            if it.isSeason {
                season += 1
                label = "Сезон \(season)"
            }
            let a = lib(it)
            let shown = a ?? Anime(slug: "kiku:\(it.shikimori ?? it.original)", title: it.name, cover: it.poster,
                                   year: it.year.map(String.init), type: it.formatLabel, status: it.statusLabel)
            return RelatedTitle(label: label, anime: shown, isCurrent: it.current, inChain: true,
                                afterSeason: it.isSeason ? 0 : season, onLib: a != nil, fromKiku: true, poster: it.poster)
        }
        if result.count == 1 { result = [] }
        let inChain = Set(result.map(\.anime.slug))
        var seen = Set<String>()
        for it in k.franchise {
            guard let a = lib(it), !inChain.contains(a.slug), seen.insert(a.slug).inserted else { continue }
            result.append(RelatedTitle(label: it.relation, anime: a, fromKiku: true, poster: it.poster))
        }
        log("Сезоны \(anime.slug) по Kiku: порядок \(k.watchOrder.count), найдено на AnimeLib \(result.filter(\.onLib).count), франшиза \(k.franchise.count)")
        return result.isEmpty ? nil : result
    }
}

/// Seasons per title, kept on disk for three days: the site answers
/// /relations slowly (several seconds for long series).
private actor FranchiseCache {
    static let shared = FranchiseCache()

    private struct Entry: Codable {
        let titles: [RelatedTitle]
        let at: Date
    }

    private var items: [String: Entry]
    private var tasks: [String: Task<[RelatedTitle], Error>] = [:]

    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("franchise-5.json")
    }

    init() {
        let data = try? Data(contentsOf: Self.file)
        items = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func get(_ slug: String) -> [RelatedTitle]? {
        guard let e = items[slug], Date().timeIntervalSince(e.at) < 3 * 86400 else { return nil }
        return e.titles
    }

    func set(_ slug: String, _ value: [RelatedTitle]) {
        items[slug] = Entry(titles: value, at: Date())
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: Self.file, options: .atomic) }
    }

    func running(_ slug: String) -> Task<[RelatedTitle], Error>? { tasks[slug] }
    func setRunning(_ slug: String, _ task: Task<[RelatedTitle], Error>?) { tasks[slug] = task }
}

/// The seasons under the comments: one card, the whole list opens from it.
struct SeasonsPreview: View {
    let items: [RelatedTitle]
    let open: () -> Void

    private var chain: [RelatedTitle] { items.filter(\.inChain) }
    private var seasons: Int { chain.filter { $0.label.hasPrefix("Сезон") }.count }
    private var current: RelatedTitle? { items.first(where: \.isCurrent) }

    private var summary: String {
        var parts: [String] = []
        if seasons > 0 { parts.append(SeasonsList.count(seasons, "сезон", "сезона", "сезонов")) }
        let films = chain.count - seasons
        if films > 0 { parts.append(SeasonsList.count(films, "фильм или спешл", "фильма или спешла", "фильмов и спешлов")) }
        let side = items.count - chain.count
        if side > 0 { parts.append(SeasonsList.count(side, "связанный", "связанных", "связанных")) }
        return parts.joined(separator: " · ")
    }

    /// Up to five covers of the line, the current one ringed.
    private var covers: [RelatedTitle] {
        let line = chain.isEmpty ? items : chain
        guard line.count > 5, let c = line.firstIndex(where: \.isCurrent) else { return Array(line.prefix(5)) }
        let start = min(max(c - 2, 0), line.count - 5)
        return Array(line[start..<start + 5])
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text(chain.isEmpty ? "Связанное" : "Все сезоны")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if let current, current.inChain, !current.label.isEmpty {
                    Text("Сейчас: \(current.label.lowercasedFirst)")
                        .font(.footnote)
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                } else {
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 4) {
                    ForEach(covers) { r in
                        RemoteImage(url: r.anime.cover ?? r.poster)
                            .frame(width: 22, height: 31)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            .overlay {
                                if r.isCurrent {
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .strokeBorder(Color.accentColor, lineWidth: 2)
                                }
                            }
                            .opacity(r.onLib ? 1 : 0.45)
                    }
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
    }
}

/// Every season in watching order, then the side titles, each with a line on
/// what it is. A sheet on a phone, the right column on a wide iPad.
struct SeasonsList: View {
    let items: [RelatedTitle]
    /// Pauses the video before a title opens over it.
    let onOpen: () -> Void
    /// Set in the iPad's column: a cross instead of «Готово».
    var onClose: (() -> Void)?

    @State private var opened: RelatedTitle?
    @Environment(\.dismiss) private var dismiss

    private var chain: [RelatedTitle] { items.filter(\.inChain) }
    private var side: [RelatedTitle] { items.filter { !$0.inChain } }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if !chain.isEmpty {
                        Section {
                            ForEach(Array(chain.enumerated()), id: \.element.id) { i, r in
                                row(r, number: i + 1).id(r.id)
                            }
                        } header: {
                            Text("Порядок просмотра")
                        } footer: {
                            Text(chain.first?.fromKiku == true
                                 ? "Порядок просмотра по данным Kiku (kiku.moe). Фильмы и спешлы стоят там, где их стоит смотреть между сезонами."
                                 : "Сезоны идут один за другим по связям «предыстория → продолжение» на AnimeLib. Фильмы и спешлы стоят там, где они выходили между сезонами.")
                        }
                    }
                    if !side.isEmpty {
                        Section {
                            ForEach(side) { r in row(r, number: nil) }
                        } header: {
                            Text(chain.isEmpty ? "Связанное" : "Ещё из франшизы")
                        } footer: {
                            Text("Не продолжает основную историю: можно смотреть отдельно, в любой момент.")
                        }
                    }
                }
                .task {
                    guard let cur = items.first(where: \.isCurrent) else { return }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    proxy.scrollTo(cur.id, anchor: .center)
                }
            }
            .navigationTitle(chain.isEmpty ? "Связанное" : "Все сезоны")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if let onClose {
                        Button(action: onClose) { Image(systemName: "xmark") }
                            .accessibilityLabel("Закрыть")
                    } else {
                        Button("Готово") { dismiss() }
                    }
                }
            }
        }
        .sheet(item: $opened) { r in
            RelatedTitleSheet(anime: r.anime)
        }
    }

    private func row(_ r: RelatedTitle, number: Int?) -> some View {
        Button {
            // The one playing stays as it is: it is already open under the list.
            guard !r.isCurrent, r.onLib else { return }
            onOpen()
            opened = r
        } label: {
            HStack(spacing: 12) {
                if let number {
                    Text("\(number)")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(r.isCurrent ? Color.accentColor : .secondary)
                        .frame(width: 22)
                }
                CoverView(url: r.anime.cover ?? r.anime.thumb ?? r.poster, cornerRadius: 6)
                    .frame(width: 52, height: 78)
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.anime.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(facts(r))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(Self.explain(r))
                        .font(.caption)
                        .foregroundStyle(r.isCurrent ? Color.accentColor : .secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if r.isCurrent {
                    Image(systemName: "play.circle.fill")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(r.onLib ? 1 : 0.5)
        .listRowBackground(r.isCurrent ? Color.accentColor.opacity(0.12) : nil)
    }

    private func facts(_ r: RelatedTitle) -> String {
        if !r.onLib { return [r.anime.year, "нет на AnimeLib"].compactMap { $0 }.joined(separator: " · ") }
        return [r.anime.type == "Неизвестный" ? nil : r.anime.type, r.anime.year, r.anime.status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// What the title is to the one being watched, in plain words.
    static func explain(_ r: RelatedTitle) -> String {
        if r.isCurrent { return [r.label, "смотрите сейчас"].filter { !$0.isEmpty }.joined(separator: " · ") }
        if r.inChain {
            if r.label.hasPrefix("Сезон") { return r.label }
            return r.afterSeason > 0 ? "\(r.label.isEmpty ? "Вставка" : r.label) после сезона \(r.afterSeason)"
                : "\(r.label.isEmpty ? "Вставка" : r.label) до первого сезона"
        }
        switch r.label.lowercased() {
        case "одна вселенная": return "Тот же мир, другая история"
        case "спин-офф", "ответвление": return "Спин-офф: ответвление от основной истории"
        case "альтернативная история", "альтернативная версия": return "Другая версия тех же событий"
        case "ремейк": return "Ремейк: те же события заново"
        case "пересказ", "обобщение": return "Пересказ уже вышедших серий, можно пропустить"
        case "сайд-стори", "побочная история": return "Побочная история, не обязательна для сюжета"
        case "другое", "связанное", "":
            switch r.anime.type {
            case "Клип": return "Музыкальный клип"
            case "ONA" where r.anime.title.contains("PV"): return "Промо-ролик"
            case "TV Сериал", "Фильм": return "Отдельная история, связанная с этой"
            default: return "Дополнительный материал"
            }
        default: return r.label
        }
    }

    static func count(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10, m100 = n % 100
        let word = m10 == 1 && m100 != 11 ? one : (2...4).contains(m10) && !(12...14).contains(m100) ? few : many
        return "\(n) \(word)"
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

/// A related title opened from the watch screen.
struct RelatedTitleSheet: View {
    let anime: Anime
    @Namespace private var namespace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AnimeDetailView(anime: anime, namespace: namespace)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }
                    }
                }
        }
    }
}
