import SwiftUI

/// Title page laid out like Aidoku's manga page: cover and title on top,
/// labels, description, tags, a big watch button and the episode list.
struct AnimeDetailView: View {
    let anime: Anime
    let namespace: Namespace.ID

    @State private var details: AnimeDetails?
    @State private var episodes: [Episode] = []
    /// Grows each time the page is loaded: the rows ask about the dub anew.
    @State private var loads = 0
    @State private var loading = true
    @State private var error: String?
    /// The episodes are last time's, from the phone, until the site answers.
    @State private var old = false
    /// The site didn't answer the last time.
    @State private var silent = false
    @State private var descriptionExpanded = false
    /// The order picked for this title; each title keeps its own.
    @State private var orderRaw: String?
    @AppStorage(Prefs.Key.quality) private var downloadQuality = 0

    // Picking several episodes to download or delete.
    @State private var selecting = false
    @State private var selected: Set<Int> = []
    /// Where each row is, for picking by sliding. Not observed: a row
    /// coming on screen must not redraw the whole page.
    @State private var rowFrames = RowFrames()
    /// While a finger slides down the marks column: pick or unpick.
    @State private var pickMode: Bool?
    @GestureState private var pickTouch = false
    @State private var showOrder = false
    /// Width of the «13 серий» row, for the short sort label on small screens.
    @State private var headerWidth: CGFloat = 400
    @State private var loadedDubsFor: String?
    @State private var showKikuLink = false
    /// Seasons, films and related titles, for the «Сезоны» button.
    @State private var related: [RelatedTitle] = []
    @State private var showSeasons = false
    /// The next episode's day, from Kiku, for titles still coming out.
    @State private var upcoming: (at: Date, number: Int?)?
    @State private var movingToCompleted = false

    private var order: EpisodeOrder {
        EpisodeOrder(rawValue: orderRaw ?? EpisodeOrder.stored(for: anime.slug)) ?? .unwatched
    }
    private var dm: DownloadManager { DownloadManager.shared }

    private var store: Store { Store.shared }
    private var sync: SiteSync { SiteSync.shared }
    private var shown: Anime { details?.anime ?? anime }
    private var siteURL: URL? { URL(string: "\(Prefs.site)/ru/anime/\(anime.slug)") }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                if let error, details == nil || episodes.isEmpty {
                    ErrorView(message: error) { Task { await load() } }
                        .padding(.top, 40)
                } else {
                    episodeList
                }
            }
            .coordinateSpace(.named(Self.listSpace))
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
        // The last episode clear of the floating tab bar.
        .tabBarRoom()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let siteURL {
                        Link(destination: siteURL) { Label("Открыть на сайте", systemImage: "safari") }
                        ShareLink(item: siteURL) { Label("Поделиться", systemImage: "square.and.arrow.up") }
                    }
                    Picker(selection: orderBinding) {
                        ForEach(EpisodeOrder.allCases) { o in Text(o.title).tag(o) }
                    } label: {
                        Label("Порядок серий", systemImage: "arrow.up.arrow.down")
                    }
                    if KikuSync.shared.isConnected {
                        Divider()
                        Button {
                            showKikuLink = true
                        } label: {
                            if let mapped = KikuSync.shared.mappedTitle(for: anime.slug) {
                                Label("Kiku: \(mapped.title)", systemImage: "link")
                            } else {
                                Label("Привязать тайтл в Kiku", systemImage: "link.badge.plus")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityIdentifier("title.menu")
            }
        }
        .sheet(isPresented: $showKikuLink) {
            KikuLinkSheet(anime: shown).solidSheet()
        }
        .task {
            if details == nil { await load() }
        }
        .renewsWhenSiteAnswers(silent) { if !loading { await load() } }
        // For the «Перенести в «Просмотрено»» button.
        .task { await Fillers.shared.load(anime) }
        .task { if ListFolders.cached.isEmpty, Auth.shared.isLoggedIn { _ = await ListFolders.load() } }
        .sheet(isPresented: $showSeasons) {
            SeasonsList(items: related, onOpen: { TabRouter.shared.open($0) }).solidSheet()
        }
        .onAppear { if !episodes.isEmpty { prepareNext() } }
        .onDisappear {
            NowPlaying.shared.titleClosed(slug: anime.slug)
            if selecting { endSelecting() }
        }
        .scrollDisabled(pickTouch)
        .onChange(of: pickTouch) { _, on in if !on { pickMode = nil } }
        // The picking bar itself is drawn at the app's root; it shows these.
        .onChange(of: selected) { _, _ in syncBar() }
        .onChange(of: dm.items.count) { _, _ in if selecting { syncBar() } }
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
                        .font(.title2.bold())
                        .lineLimit(4)
                        .minimumScaleFactor(0.75)
                        .textSelection(.enabled)
                        .padding(.bottom, 4)
                    if let sub = shown.subtitle {
                        Text(sub)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(releaseShown ? 1 : 2)
                            .padding(.bottom, 6)
                    }
                    facts
                        .padding(.bottom, releaseShown ? 6 : 10)
                    if let total = details?.plannedEpisodes, releaseShown {
                        releaseCount(out: episodes.count, total: total)
                            .padding(.bottom, 10)
                    }
                    actionButtons
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 171)
            .padding(.horizontal, 16)
            .padding(.bottom, 14)

            if let summary = details?.summary, !summary.isEmpty {
                ExpandableText(text: summary, expanded: $descriptionExpanded)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }

            // Not loaded isn't «no episodes»: «Повторить» below is the button then.
            if error == nil || !episodes.isEmpty {
                watchButton
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
            }
        }
        .animation(.default, value: details != nil)
    }

    /// «Онгоинг · TV Сериал · 1999 · 1 180 серий · ★ 9.5»: one grey line,
    /// like the lines under covers, not a row of little boxes.
    private var facts: some View {
        var parts: [Text] = []
        if let status = shown.status { parts.append(Text(status)) }
        if let type = shown.type { parts.append(Text(type)) }
        if let year = shown.year.flatMap(Self.yearOnly) { parts.append(Text(year)) }
        if releaseShown {
            // Out so far and how many there will be: the bar under this line.
        } else if let total = details?.plannedEpisodes, episodes.isEmpty, !loading || loads > 1 {
            // Not while the page is read the first time: the description
            // comes before the episodes, and «Вышло 11 из 26» would follow.
            parts.append(Text("\(total) \(plural(total))"))
        } else if !episodes.isEmpty {
            parts.append(Text("\(episodes.count) \(plural(episodes.count))"))
        }
        if let rating = shown.rating { parts.append(Text("★ \(rating)")) }
        if let age = shown.ageRestriction, age.contains("18") {
            parts.append(Text(age).foregroundColor(.red))
        }
        let line = parts.enumerated().reduce(Text("")) { acc, p in
            p.offset == 0 ? p.element : acc + Text(" · ") + p.element
        }
        return line
            .font(.meta)
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }

    /// Still coming out: some of the planned episodes are out.
    private var releaseShown: Bool {
        guard let total = details?.plannedEpisodes, !episodes.isEmpty else { return false }
        return total > episodes.count
    }

    /// How much of the season is out: «Вышло 11 из 26».
    private func releaseCount(out: Int, total: Int) -> some View {
        Text("Вышло \(out) из \(total)")
            .font(.meta)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Вышло \(out) серий из \(total)")
    }

    /// «20 октября 1999 г.» → «1999».
    static func yearOnly(_ s: String) -> String? {
        s.range(of: #"\d{4}"#, options: .regularExpression).map { String(s[$0]) } ?? s
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            ListStatusButton(anime: shown)
            // The site and sharing stay in the ⋯ menu at the top.
            if related.count > 1 {
                Button { showSeasons = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack")
                            .foregroundStyle(Color.accentColor)
                        Text("Сезоны")
                    }
                }
                .buttonStyle(CapsuleButtonStyle())
                .accessibilityIdentifier("title.seasons")
                .transition(.opacity)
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
        // The very start of the first episode isn't begun yet.
        if let r = resume, !(r.episode.id == episodes.first?.id && r.position <= 10) {
            return r.position > 10 ? "Продолжить · \(ep.title) с \(Timecode.display(r.position))" : "Продолжить · \(ep.title)"
        }
        return "Смотреть · \(ep.title)"
    }

    /// Every episode out is watched: the button has nothing to continue.
    private var caughtUp: Bool {
        // As the list sees it: a spot left inside the last episode on one
        // device doesn't undo the site having it watched.
        guard resume != nil, let ep = nextEpisode, ep == episodes.last else { return false }
        return sync.isWatched(ep, line: watchLine) || sync.isPlayedOut(ep.id, at: 0)
    }

    /// Out in full: no more episodes are coming.
    private var complete: Bool {
        if let total = details?.plannedEpisodes, total > episodes.count { return false }
        let status = (shown.status ?? "").lowercased()
        return status.contains("заверш") || status.contains("вышел")
    }

    /// The account's «Просмотрено» list, and whether the title is in it.
    private var completedFolder: BookmarkFolder? {
        ListFolders.cached.first { ListFolders.kikuStatus($0.name) == "completed" }
    }
    private var inCompleted: Bool {
        guard let id = completedFolder?.id else { return false }
        return sync.bookmarks[anime.slug]?.status == id
    }

    @ViewBuilder
    private var watchButton: some View {
        if loading && episodes.isEmpty {
            Button {} label: { Text("Загрузка…") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(true)
        } else if caughtUp, complete, !inCompleted, Auth.shared.isLoggedIn {
            // All of it watched: the title goes to «Просмотрено».
            Button { moveToCompleted() } label: {
                if movingToCompleted { ProgressView().tint(.white) } else {
                    Label("Перенести в «Просмотрено»", systemImage: "checkmark")
                }
            }
            .buttonStyle(PrimaryButtonStyle(fill: .fresh))
            .disabled(movingToCompleted)
        } else if caughtUp, complete {
            // In «Просмотрено» already: it starts again from the first episode.
            Button { if let first = episodes.first { play(first) } } label: {
                Text("Смотреть заново · \(episodes.first?.title ?? "")")
            }
            .buttonStyle(PrimaryButtonStyle(fill: Color(uiColor: .tertiarySystemFill), text: .primary))
        } else if caughtUp {
            // Watched up to the last episode out: when the next one comes.
            Button {} label: { Text(nextAirTitle) }
                .buttonStyle(PrimaryButtonStyle(fill: Color(uiColor: .tertiarySystemFill), text: .secondary))
                .allowsHitTesting(false)
        } else {
            Button {
                if let ep = nextEpisode { play(ep) }
            } label: {
                Text(watchButtonTitle)
            }
            .buttonStyle(PrimaryButtonStyle(progress: resumeFraction))
            .disabled(nextEpisode == nil)
        }
    }

    /// «Серия 13 · завтра в 18:30»; without a date, just which one is next.
    private var nextAirTitle: String {
        // What Kiku said of an episode that is out since says nothing of the next.
        let upcoming = UpcomingRule.isOut(self.upcoming?.number, episodes: episodes) ? nil : self.upcoming
        let number = upcoming?.number ?? ((episodes.last.flatMap { Int($0.number) } ?? episodes.count) + 1)
        guard let at = upcoming?.at else { return "Серия \(number) · дата пока неизвестна" }
        let day = Self.airDay(at)
        return "Серия \(number) · \(day.prefix(1).lowercased() + day.dropFirst())"
    }

    private func moveToCompleted() {
        guard let folder = completedFolder else { return }
        movingToCompleted = true
        Task {
            defer { movingToCompleted = false }
            do {
                try await sync.moveToList(shown, status: folder.id)
            } catch {
                log("Перенос в «\(folder.name)»: \(error.localizedDescription)")
                return
            }
            if KikuSync.shared.isConnected {
                try? await KikuSync.shared.setListStatus(anime: shown, status: "completed")
            }
        }
    }

    private var multiSeason: Bool { Set(episodes.map(\.season)).count > 1 }

    private var watchLine: Int? { sync.watchedLine(slug: anime.slug, episodes: episodes) }

    // A Group, not a VStack: each row becomes its own item of the lazy stack,
    // so frames load only for the rows on screen, not for the whole list.
    @ViewBuilder
    private var episodeList: some View {
        Group {
            Group {
                if selecting { pickHeader } else { listHeader }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .animation(.snappy(duration: 0.25), value: selecting)

            Divider()

            if loading && episodes.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(30)
            }

            // Worked out once per redraw: a long series (1000+ episodes)
            // was filtered again for each use.
            let list = visible
            if !loading, !episodes.isEmpty, list.isEmpty {
                Text(order.empty)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(30)
            }

            let line = watchLine
            let seasons = multiSeason
            let upcoming = upcoming.flatMap { UpcomingRule.isComing($0, episodes: episodes) ? $0 : nil }
            if order == .newest, let upcoming { upcomingRow(upcoming) }
            ForEach(list) { ep in
                VStack(spacing: 0) {
                    episodeButton(ep, line: line, seasons: seasons)
                    Divider().padding(.leading, 16)
                }
            }
            if order == .oldest || order == .unwatched, let upcoming { upcomingRow(upcoming) }
            // Room for the picking bar under the last episode.
            if selecting { Color.clear.frame(height: sel.barHeight + 20) }
        }
    }

    /// «Серия 12 · пятница, 18 декабря в 18:30», as the site shows it.
    private func upcomingRow(_ u: (at: Date, number: Int?)) -> some View {
        let number = u.number ?? (episodes.count + 1)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemFill))
                    .frame(width: 168, height: 95)
                    .overlay {
                        Image(systemName: "calendar.badge.clock")
                            .font(.system(size: 30))
                            .foregroundStyle(Color.accentColor)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Серия \(number)")
                        .font(.cardTitle)
                    Text(Self.airDay(u.at))
                        .font(.meta)
                        .foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("episode.upcoming")
            Divider().padding(.leading, 16)
        }
    }

    static func airDay(_ d: Date) -> String {
        let cal = Calendar.current
        let time = d.formatted(.dateTime.hour().minute().locale(.ru))
        if cal.isDateInToday(d) { return "Сегодня в \(time)" }
        if cal.isDateInTomorrow(d) { return "Завтра в \(time)" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EEEE, d MMMM"
        return "\(f.string(from: d)) в \(time)"
    }

    private var orderBinding: Binding<EpisodeOrder> {
        // A long list changes at once: animating a thousand rows froze the page.
        Binding(get: { order }, set: { o in
            EpisodeOrder.store(o, for: anime.slug)
            if episodes.count > 150 { orderRaw = o.rawValue } else { withAnimation { orderRaw = o.rawValue } }
        })
    }

    /// The episodes in the order picked, or only some of them.
    private var visible: [Episode] {
        switch order {
        case .oldest: return episodes
        case .newest: return episodes.reversed()
        case .downloaded: return episodes.filter { dm.item($0.id)?.state == .done && dm.local($0.id) != nil }
        case .unwatched:
            let l = watchLine
            return episodes.filter { !sync.isWatched($0, line: l) }
        }
    }

    /// The order menu and «Скачать»; how many there are is in the grey
    /// line under the title.
    private var listHeader: some View {
        HStack(spacing: 8) {
            if episodes.isEmpty && !loading {
                Text("Нет серий")
                    .font(.sectionTitle)
            }
            if !episodes.isEmpty {
                Button { showOrder = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.arrow.down")
                            .foregroundStyle(Color.accentColor)
                        Text(order.short(narrow: headerWidth < 390))
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize()
                }
                .buttonStyle(CapsuleButtonStyle())
                .layoutPriority(1)
                // The same small popover with an arrow as the dub list in the player.
                .popover(isPresented: $showOrder, arrowEdge: .top) {
                    OrderList(order: order) { o in
                        showOrder = false
                        orderBinding.wrappedValue = o
                    }
                    .presentationCompactAdaptation(.popover)
                }
                .accessibilityLabel("Порядок серий: \(order.title)")
                Spacer(minLength: 8)
                Button(action: beginSelecting) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.to.line")
                            .foregroundStyle(Color.accentColor)
                        Text("Скачать")
                    }
                    .fixedSize()
                }
                .buttonStyle(CapsuleButtonStyle())
                .layoutPriority(1)
                .accessibilityLabel("Выбрать серии для скачивания")
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
    }

    /// While picking: how many, and quick picks.
    private var pickHeader: some View {
        HStack(spacing: 8) {
            // The quick picks keep their whole words; the title gives way.
            Text(selected.isEmpty ? "Выберите серии" : "Выбрано \(selected.count)")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .contentTransition(.numericText())
            Spacer(minLength: 4)
            quickPick("Непросмотренные") {
                let l = watchLine
                let ids = episodes.filter { ep in
                    !sync.isWatched(ep, line: l) && dm.item(ep.id)?.state != .done
                }.map(\.id)
                selected.formUnion(ids)
            }
            quickPick(selected.count == visible.count ? "Снять все" : "Все") {
                if selected.count == visible.count { selected.removeAll() } else { selected = Set(visible.map(\.id)) }
            }
        }
    }

    private func quickPick(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            Text(title)
                .fixedSize()
        }
        .buttonStyle(CapsuleButtonStyle())
        .layoutPriority(1)
    }

    @ViewBuilder
    private func episodeButton(_ ep: Episode, line: Int?, seasons: Bool) -> some View {
        let item = dm.item(ep.id)
        let isOn = selecting && selected.contains(ep.id)
        HStack(spacing: 0) {
            if selecting {
                // The marks column: a tap picks the episode, a slide up or
                // down picks every episode it passes. The rest of the row
                // scrolls the list as usual.
                SelectMark(selected: isOn, item: item)
                    .padding(.leading, 16)
                    .padding(.trailing, 2)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.snappy(duration: 0.18)) { toggle(ep.id) } }
                    .gesture(dragPick)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Button {
                if selecting {
                    withAnimation(.snappy(duration: 0.18)) { toggle(ep.id) }
                } else {
                    play(ep)
                }
            } label: {
                EpisodeRow(episode: ep, season: seasons ? ep.season : nil,
                           progress: store.progress[ep.id],
                           watched: sync.isWatched(ep, line: line),
                           resumeAt: resume?.episode == ep ? resume?.position : nil,
                           fallback: details?.background ?? shown.cover,
                           animeSlug: anime.slug, loads: loads)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("episode.row")
            .overlay(alignment: .trailing) {
                if !selecting, let item, item.state == .done || item.isActive {
                    downloadMark(item)
                }
            }
        }
        // The marks column as tall as the row, so it is easy to hit.
        .fixedSize(horizontal: false, vertical: true)
        .background(isOn ? Color.accentColor.opacity(0.12) : Color.clear)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.listSpace)) } action: { f in
            // Kept all the time: a row's place in the list doesn't move
            // while scrolling, and picking needs it from the first touch.
            rowFrames.frames[ep.id] = f
        }
    }

    /// On the phone: a mark only. Downloading: a stop button of its own,
    /// outside the row's button, with a 44 pt place to hit.
    @ViewBuilder
    private func downloadMark(_ item: DownloadItem) -> some View {
        if item.isActive {
            Button {
                withAnimation { dm.cancel(item.id) }
            } label: {
                DownloadIcon(item: item, available: true)
                    .frame(width: 24, height: 24)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 6)
            .accessibilityLabel("Остановить скачивание")
        } else {
            DownloadIcon(item: item, available: true)
                .frame(width: 24, height: 24)
                .padding(.trailing, 16)
                .allowsHitTesting(false)
        }
    }

    // MARK: Picking episodes

    private static let listSpace = "episodeList"

    /// Not on the phone yet (and not downloading): these get downloaded.
    private var toDownload: [Episode] {
        episodes.filter { ep in
            selected.contains(ep.id) && dm.local(ep.id) == nil && dm.item(ep.id)?.isActive != true
        }
    }

    /// On the phone or downloading: these get deleted.
    private var toDelete: [Int] {
        episodes.map(\.id).filter { id in
            selected.contains(id) && (dm.local(id) != nil || dm.item(id)?.isActive == true)
        }
    }

    private func toggle(_ id: Int) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private var sel: EpisodeSelection { EpisodeSelection.shared }

    private func beginSelecting() {
        selected = []
        if sel.dubs.isEmpty || loadedDubsFor != anime.slug {
            sel.dubs = []
            sel.dub = nil
        }
        sel.onClose = endSelecting
        sel.onDownload = downloadSelected
        sel.onDelete = deleteSelected
        syncBar()
        withAnimation(.spring(duration: 0.4, bounce: 0)) {
            selecting = true
            sel.active = true
        }
        Task { await loadDubs() }
    }

    /// What the picking bar counts.
    private func syncBar() {
        sel.toDownload = toDownload.count
        sel.toDelete = toDelete.count
    }

    private func endSelecting() {
        withAnimation(.spring(duration: 0.4, bounce: 0)) {
            selecting = false
            selected = []
            sel.active = false
        }
        sel.onClose = {}
        sel.onDownload = {}
        sel.onDelete = {}
        pickMode = nil
    }

    /// The dubs of this title, AnimeLib's player first, then Kodik's, from
    /// its first episode; the one chosen for the title comes first and is picked.
    private func loadDubs() async {
        guard sel.dubs.isEmpty, !episodes.isEmpty else { return }
        // Several episodes: the first may have no AnimeLib player at all, or
        // its request may fail; the newest ones have the most dubs.
        var probe = [episodes.first, episodes.last, episodes.dropLast().last].compactMap { $0 }
        probe += episodes.filter { selected.contains($0.id) }.prefix(2)
        var ids = Set<Int>()
        probe = probe.filter { ids.insert($0.id).inserted }
        var found: [Translation] = []
        for ep in probe {
            guard let info = try? await API.shared.episode(ep.id) else { continue }
            Store.shared.rememberTeams(info.translations)
            found += info.translations.filter(\.isSupported)
            if found.count >= 2 { break }
        }
        found = TranslationPicker.sorted(found, slug: anime.slug)
        var seen = Set<String>()
        var list: [DubChoice] = []
        for t in found {
            let d = DubChoice(teamId: t.teamId, name: t.team)
            if seen.insert(d.id).inserted { list.append(d) }
        }
        log("Скачивание: озвучек для загрузки \(list.count) (проверено серий \(probe.count))")
        guard !list.isEmpty else { return }
        sel.dubs = list
        loadedDubsFor = anime.slug
        // This title's favourite dub (★ in the player), else the one last chosen here.
        let favorite = Prefs.favoriteDub(for: anime.slug).flatMap { id in list.first { $0.teamId == id } }
        if sel.dub == nil || !list.contains(sel.dub!) {
            if let favorite {
                sel.dub = favorite
            } else if let chosen = TranslationPicker.choose(found, slug: anime.slug) {
                sel.dub = DubChoice(teamId: chosen.teamId, name: chosen.team)
            } else {
                sel.dub = list.first
            }
        }
    }

    private func downloadSelected() {
        let picks = toDownload
        guard !picks.isEmpty else { return }
        let team = sel.dub?.teamId
        let q = downloadQuality
        let title = shown
        let all = episodes
        let animeId: Int? = shown.id
        endSelecting()
        Task {
            await DownloadManager.shared.startMany(anime: title, animeId: animeId, episodes: all, picks: picks,
                                                   teamId: team, quality: q)
        }
    }

    private func deleteSelected() {
        let ids = toDelete
        withAnimation {
            for id in ids {
                if dm.item(id)?.isActive == true { dm.cancel(id) } else { dm.delete(id) }
            }
            selected.subtract(ids)
        }
    }

    /// A slide along the marks column, as in Photos: every episode passed
    /// over is picked (or unpicked, if the first one was picked). The list
    /// stands still meanwhile.
    private var dragPick: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.listSpace))
            .updating($pickTouch) { _, touching, _ in touching = true }
            .onChanged { v in
                if pickMode == nil {
                    guard let id = row(at: v.startLocation.y) else { return }
                    pickMode = !selected.contains(id)
                }
                if let pick = pickMode { apply(pick, from: v.startLocation.y, to: v.location.y) }
            }
            .onEnded { _ in pickMode = nil }
    }

    private func row(at y: CGFloat) -> Int? {
        rowFrames.frames.first { $0.value.minY <= y && y < $0.value.maxY }?.key
    }

    private func apply(_ pick: Bool, from a: CGFloat, to b: CGFloat) {
        let lo = min(a, b), hi = max(a, b)
        let ids = rowFrames.frames.filter { $0.value.maxY > lo && $0.value.minY < hi }.map(\.key)
        withAnimation(.snappy(duration: 0.15)) {
            if pick { selected.formUnion(ids) } else { selected.subtract(ids) }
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
        guard !BackSwipe.busy else { return }
        // The site's list then comes while it plays.
        NowPlaying.shared.open(anime: shown, episodes: episodes, start: ep, fromPhone: old)
    }

    private func plural(_ n: Int) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return "серия" }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return "серии" }
        return "серий"
    }

    private func load() async {
        loading = true
        loads += 1
        error = nil
        let started = Date()
        // Opened before in this launch: its description at once, the fresh
        // one replaces it when it comes.
        if details == nil {
            if let kept = API.shared.keptDetails(anime.slug) {
                details = kept
            } else if let last = await API.kept({ try await API.shared.details(anime.slug) }) {
                details = last
            }
        }
        if episodes.isEmpty, let last = await API.kept({ try await API.shared.episodes(anime.slug) }), !last.isEmpty {
            episodes = last
            old = true
            log("Тайтл \(anime.slug): серии с прошлого раза, \(last.count)")
        }
        // The seasons are looked for beside the page, not after it: they
        // take a few answers of their own (Kiku, then the site's search).
        if related.isEmpty {
            Task {
                if let items = try? await API.shared.franchise(of: anime) {
                    withAnimation { related = items }
                }
            }
        }
        async let d = API.shared.details(anime.slug)
        async let e = API.shared.episodes(anime.slug)
        async let site: SiteBookmark? = SiteSync.shared.refresh(anime.slug)
        async let shared: Void = ProgressSync.shared.pull(maxAge: 10)
        // The description as soon as it comes; only the episodes wait for
        // the site's spot and the other devices, so their marks don't jump.
        let early = try? await d
        if let early { withAnimation { details = early } }
        _ = await site
        await shared
        do {
            let dd = try await d
            // What came is shown even when the episodes didn't.
            if early == nil { withAnimation { details = dd } }
            let ee = try await e
            KikuSync.shared.cacheMeta(slug: anime.slug, otherNames: dd.otherNames, shikimoriId: dd.shikimoriId)
            Task { await EpisodeNames.shared.load(slug: anime.slug, shikimoriId: dd.shikimoriId) }
            // Asked anew each time the page is loaded: the date moves on.
            if let status = dd.anime.status?.lowercased(), status.contains("онгоинг") || status.contains("анонс") {
                Task {
                    if let u = await KikuSync.shared.nextEpisode(for: dd.anime) {
                        log("Kiku: следующая серия «\(dd.anime.title)» — \(Self.airDay(u.at))")
                        withAnimation { upcoming = u }
                    }
                }
            }
            // A long list appears at once, without animating every row.
            if ee.count > 150 || episodes == ee { episodes = ee } else { withAnimation { episodes = ee } }
            old = false
            silent = false
            NowPlaying.shared.model?.takeList(ee, of: anime.slug)
            log("Тайтл \(anime.slug): серии показаны через \(String(format: "%.1f", Date().timeIntervalSince(started))) с")
            prepareNext()
            // The seasons for the player, found while the page is read.
            Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                API.shared.warmFranchise(dd.anime)
            }
            // Frames of the episodes the list shows first (with «Непросмотренные»
            // that is where you stopped, not episode 1), after the main video
            // has a head start.
            let first = visible.prefix(24).map(\.id)
            Task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                await EpisodeThumbnails.shared.prefetch(first)
            }
        } catch {
            if details == nil || episodes.isEmpty { self.error = error.localizedDescription }
            silent = SiteWatch.isSilence(error)
            log("Тайтл \(anime.slug): \(error.localizedDescription)")
        }
        loading = false
    }
}

private struct KikuLinkSheet: View {
    let anime: Anime
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [KikuTitleMatch] = []
    @State private var loading = false
    @State private var error: String?

    private var kiku: KikuSync { KikuSync.shared }

    var body: some View {
        NavigationStack {
            List {
                if let mapped = kiku.mappedTitle(for: anime.slug) {
                    Section("Текущая привязка") {
                        HStack {
                            Text(mapped.title)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("#\(mapped.id)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Сбросить привязку", role: .destructive) {
                            kiku.unlinkTitle(slug: anime.slug)
                        }
                    }
                }

                Section("Поиск в Kiku") {
                    if loading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else if let error {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if results.isEmpty {
                        Text("Ничего не найдено")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(results) { item in
                            Button {
                                kiku.linkTitle(slug: anime.slug, id: item.id, title: item.title)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    let meta = [item.subtitle, item.year.map(String.init), item.format?.uppercased()]
                                        .compactMap { $0 }
                                        .joined(separator: " · ")
                                    if !meta.isEmpty {
                                        Text(meta)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Привязать к Kiku")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Название тайтла")
            .onSubmit(of: .search) { Task { await runSearch() } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Найти") { Task { await runSearch() } }
                        .disabled(loading || query.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .task {
                if query.isEmpty {
                    query = anime.title
                    await runSearch()
                }
            }
        }
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        loading = true
        error = nil
        do {
            results = try await kiku.searchTitles(query: q)
        } catch {
            self.error = error.localizedDescription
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
    let fallback: URL?
    let animeSlug: String
    /// Grows each time the page is loaded.
    var loads = 0
    @State private var duration: Double?

    /// Watched, or stopped in its last seconds (the site keeps the last
    /// episode there when no next one is out yet).
    private var done: Bool {
        if watched { return true }
        guard let at = resumeAt ?? progress?.position, let d = duration ?? progress?.duration, d > 0 else { return false }
        return WatchRule.isFinished(position: at, duration: d, endingStart: progress?.endingStart)
    }

    private var fraction: Double? {
        if done { return 1 }
        if let p = progress, p.fraction > 0.02 { return p.fraction }
        if let at = resumeAt, let d = duration ?? progress?.duration, d > 0 { return min(at / d, 1) }
        return nil
    }

    private var statusLine: String? {
        if done { return "✓ Просмотрена" }
        // «Осталось 19 мин», as under the player and in the feed.
        guard let at = (resumeAt.flatMap { $0 > 10 ? $0 : nil }) ?? progress.flatMap({ $0.position > 10 ? $0.position : nil })
        else { return nil }
        if let d = duration ?? progress?.duration, d > at {
            let left = Int(((d - at) / 60).rounded())
            return "Осталось \(max(left, 1)) мин"
        }
        return "Остановились на \(Timecode.display(at))"
    }

    var body: some View {
        HStack(spacing: 12) {
            EpisodeThumb(episodeId: episode.id, fallback: fallback, duration: $duration)
                .frame(width: 168, height: 95)
                .overlay(alignment: .bottomTrailing) {
                    if let duration {
                        Text(Timecode.display(duration))
                            .font(.badge.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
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
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(episode.title)
                        .font(.cardTitle)
                        .foregroundStyle(watched ? .secondary : .primary)
                    if Fillers.shared.isFiller(episode, slug: animeSlug) { FillerBadge() }
                }
                let sub = [season.map { "Сезон \($0)" }, episode.shownName(in: animeSlug)].compactMap { $0 }.joined(separator: " · ")
                if !sub.isEmpty {
                    Text(sub)
                        .font(.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let statusLine {
                    Text(statusLine)
                        .font(.meta)
                        .foregroundStyle(watched ? Color.secondary : Color.accentColor)
                        .lineLimit(1)
                }
                if let team = Store.shared.favorite(for: animeSlug) {
                    StarredDubLine(episode: episode.id, team: team, loads: loads)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

/// «★ AniDUB» on an episode out in the starred dub, «☆ Нет в AniDUB» on one
/// that isn't; nothing until the site has said.
private struct StarredDubLine: View {
    let episode: Int
    let team: Int
    let loads: Int
    @State private var out: Bool?

    private struct Ask: Equatable { var episode: Int, team: Int, loads: Int }

    var body: some View {
        let name = Store.shared.teamNames[team] ?? "любимая озвучка"
        let out = DubsOut.shared.known(episode, team: team) ? true : out
        HStack(spacing: 4) {
            if let out {
                Image(systemName: out ? "star.fill" : "star")
                    .font(.caption2)
                    .foregroundStyle(out ? Color.accentColor : .secondary)
                Text(out ? name : "Нет в \(name)")
                    .font(.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(out.map { $0 ? "Вышла в озвучке \(name)" : "Нет в озвучке \(name)" } ?? "")
        .accessibilityHidden(out == nil)
        .task(id: Ask(episode: episode, team: team, loads: loads)) {
            if let answer = await DubsOut.shared.isOut(episode, team: team) { self.out = answer }
        }
    }
}

/// Row places for picking by sliding, kept outside SwiftUI's state.
final class RowFrames {
    var frames: [Int: CGRect] = [:]
}
