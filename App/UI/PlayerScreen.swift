import AVKit
import SwiftUI
import WebKit

/// Watch screen: the system iOS player on top, then the title, dub and
/// quality, comments, a row of episodes with frames and other seasons.
struct PlayerScreen: View {
    let model: PlayerModel
    @State private var showLogin = false
    @State private var showEpisodes = false
    @State private var showComments = false
    @State private var related: [RelatedTitle] = []
    @State private var showDubs = false
    @State private var showQualities = false
    @State private var showDownload = false
    @State private var controlsShown = false
    @Environment(\.verticalSizeClass) private var vSize
    @Environment(\.horizontalSizeClass) private var hSize
    @State private var width: CGFloat = 0
    @State private var height: CGFloat = 0
    /// iPad: comments or the seasons open in the column beside the video, as in YouTube.
    @State private var railPanel: RailPanel?
    @State private var showSeasons = false

    private enum RailPanel { case comments, seasons }

    private var auth: Auth { Auth.shared }
    private var nowPlaying: NowPlaying { NowPlaying.shared }
    /// The shrunk player always keeps the upright layout.
    private var landscape: Bool { nowPlaying.expanded && (vSize == .compact || nowPlaying.padFullScreen) }
    /// A wide iPad screen gets a column on the right, as YouTube does.
    private var railWidth: CGFloat {
        hSize == .regular && !landscape && width >= 900 && width > height ? min(420, (width * 0.34).rounded()) : 0
    }
    private var wide: Bool { railWidth > 0 }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            main
            if wide {
                rail
                    .frame(width: railWidth)
                    .modifier(PlayerGeometryReader(part: .info))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { width = $0.width; height = $0.height }
        .onChange(of: railWidth, initial: true) { _, w in nowPlaying.railWidth = w }
        .onChange(of: model.episode.id) { _, _ in if railPanel == .comments { railPanel = nil } }
        .background {
            (landscape ? Color.black : Color(uiColor: .systemBackground))
                .modifier(PlayerGeometryReader(part: .backdrop))
                .ignoresSafeArea()
        }
        .statusBarHidden(landscape)
        .persistentSystemOverlays(landscape ? .hidden : .automatic)
        .task { await model.start() }
        .task { await loadRelated() }
        .onAppear { model.screenAppeared() }
        .sheet(isPresented: $showLogin, onDismiss: {
            if auth.isLoggedIn { Task { await model.load(model.episode, resume: true) } }
        }) {
            LoginView()
        }
        .sheet(isPresented: $showEpisodes) {
            EpisodePickerSheet(model: model)
        }
        .sheet(isPresented: $showComments) {
            CommentsSheet(episode: model.episode, animeId: model.animeId, title: model.anime.title)
        }
        .sheet(isPresented: $showSeasons) {
            SeasonsList(items: related, onOpen: { model.player.pause() })
        }
    }

    /// The column on the right on a wide iPad: the episodes, or the comments
    /// or seasons opened from under the video.
    private var rail: some View {
        ZStack {
            if railPanel == .comments {
                CommentsSheet(episode: model.episode, animeId: model.animeId, title: model.anime.title) {
                    withAnimation(.spring(duration: 0.35, bounce: 0)) { railPanel = nil }
                }
                .id(model.episode.id)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if railPanel == .seasons {
                SeasonsList(items: related, onOpen: { model.player.pause() }) {
                    withAnimation(.spring(duration: 0.35, bounce: 0)) { railPanel = nil }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if model.episodes.count > 1 {
                                EpisodeStrip(model: model, vertical: true) { showEpisodes = true }
                            }
                        }
                        .padding(.vertical, 16)
                    }
                    .scrollIndicators(.hidden)
                    .task(id: model.episode.id) {
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        withAnimation { proxy.scrollTo(model.episode.id, anchor: UnitPoint(x: 0.5, y: 0.25)) }
                    }
                }
                .transition(.opacity)
            }
        }
        .background(Color(uiColor: .systemBackground))
    }

    private var main: some View {
        VStack(spacing: 0) {
            video
                // Beside the column it would share the height with the list
                // under it and come out narrower than its side of the screen.
                .frame(height: wide ? ((width - railWidth) * 9 / 16).rounded() : nil)
                // Shrinks into the small window as the screen is swiped down;
                // the small window's buttons ride on it the whole way.
                .modifier(PlayerCardReader(model: model))
                .zIndex(2)
            if !landscape {
                ScrollView {
                    info
                }
                .scrollIndicators(.hidden)
                // Everything under the video fades away on the way down.
                .modifier(PlayerGeometryReader(part: .info))
            }
        }
    }

    // MARK: Video

    private var isNative: Bool { model.mode == .native }

    private var video: some View {
        ZStack {
            Color.black
            // The video; picture in picture starts from this layer too.
            PlayerLayerView(player: model.player, pip: true)
                .opacity(isNative ? 1 : 0)
            switch model.mode {
            case .loading:
                ProgressView().tint(.white).controlSize(.large)
            case .native:
                EmptyView()
            case .kodik(let url):
                KodikView(url: url, model: model)
            case .message(let text):
                VStack(spacing: 12) {
                    Image(systemName: "play.slash")
                        .font(.largeTitle)
                    Text(text)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    if !auth.isLoggedIn {
                        Button("Войти") { showLogin = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .foregroundStyle(.white)
                .padding()
            }
        }
        // The app's own buttons, as in YouTube (the system player's panel
        // couldn't show the parts to skip).
        .overlay {
            if isNative, nowPlaying.expanded {
                PlayerControls(model: model, landscape: landscape, shown: $controlsShown) {
                    nowPlaying.collapse()
                }
            }
        }
        // The site's subtitles, over the video.
        .overlay(alignment: .bottom) {
            if isNative, nowPlaying.expanded, let text = model.subtitleText {
                Text(text)
                    .font(.system(size: landscape ? 20 : 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black, radius: 2)
                    .shadow(color: .black, radius: 1)
                    .padding(.horizontal, 16)
                    .padding(.bottom, controlsShown ? (landscape ? 104 : 62) : (landscape ? 40 : 14))
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.2), value: controlsShown)
            }
        }
        // A thin line on the video's lower edge, as in YouTube: what was
        // watched, the parts to skip in colour, and seeking.
        .overlay(alignment: .bottom) {
            // Full screen: the line goes away with the buttons.
            if isNative, nowPlaying.expanded, model.length > 0,
               !landscape || controlsShown || model.isScrubbing {
                PlayerScrubber(model: model, landscape: landscape, controlsShown: controlsShown)
                    .padding(.horizontal, landscape ? 44 : 0)
                    .padding(.bottom, landscape ? 26 : 0)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let notice = model.notice, nowPlaying.expanded {
                Text(notice)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glass(Capsule())
                    .padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        withAnimation { model.clearNotice() }
                    }
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.25), value: model.activeSkip)
        .animation(.easeInOut(duration: 0.25), value: model.notice)
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: landscape ? .infinity : nil)
        .ignoresSafeArea(edges: landscape ? .all : [])
        .simultaneousGesture((landscape || model.isScrubbing) ? nil : collapseDrag)
        // Full screen: a swipe down leaves it.
        .simultaneousGesture(landscape ? leaveFullScreenDrag : nil)
    }

    private var leaveFullScreenDrag: some Gesture {
        DragGesture(minimumDistance: 30)
            .onEnded { v in
                if v.translation.height > 80, v.translation.height > abs(v.translation.width) * 1.5 {
                    ScreenTurn.fullScreen(false)
                }
            }
    }

    /// Swipe down to shrink into the corner, swipe up to enter full screen.
    private var collapseDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in
                guard !model.isScrubbing else { return }
                guard v.translation.height > 0, v.translation.height > abs(v.translation.width) else { return }
                nowPlaying.dragChanged(v.translation.height)
            }
            .onEnded { v in
                guard !model.isScrubbing else { return }
                if v.translation.height < -48, abs(v.translation.height) > abs(v.translation.width) * 1.3 {
                    nowPlaying.dragEnded(0, velocity: 0)
                    ScreenTurn.fullScreen(true)
                    return
                }
                nowPlaying.dragEnded(v.translation.height, velocity: v.velocity.height)
            }
    }

    // MARK: Info under the video

    private var episodeLine: String {
        var line = model.episode.shownLabel(in: model.anime.slug)
        if let at = model.resumedAt {
            line += " · продолжаем с \(Timecode.display(at))"
            if model.resumedFromSite { line += ", как на сайте" }
        }
        return line
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.anime.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    Text(episodeLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 0)
            }

            // All four fit on the screen: the dub name gives way (cut with
            // «…») and the rest keep their size.
            HStack(spacing: 8) {
                dubMenu
                    .layoutPriority(0)
                qualityMenu
                    .fixedSize()
                    .layoutPriority(1)
                downloadButton
                    .fixedSize()
                    .layoutPriority(1)
                watchedButton
                    .fixedSize()
                    .layoutPriority(1)
                Spacer(minLength: 0)
            }


            if !auth.isLoggedIn {
                Button { showLogin = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.title2)
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Войти в AnimeLib")
                                .font(.subheadline.weight(.semibold))
                            Text("Плеер AnimeLib с выбором озвучки и продолжение с сайта работают после входа.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // Comments and seasons side by side, two halves of one row.
            HStack(alignment: .top, spacing: 10) {
                CommentsPreview(episode: model.episode, compact: !related.isEmpty) {
                    if wide {
                        withAnimation(.spring(duration: 0.35, bounce: 0)) { railPanel = .comments }
                    } else {
                        showComments = true
                    }
                }
                if !related.isEmpty {
                    SeasonsPreview(items: related) {
                        if wide {
                            withAnimation(.spring(duration: 0.35, bounce: 0)) { railPanel = .seasons }
                        } else {
                            showSeasons = true
                        }
                    }
                    .transition(.opacity)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            // On a wide iPad the episodes live in the column on the right.
            if !wide, model.episodes.count > 1 {
                EpisodeStrip(model: model) { showEpisodes = true }
                    .padding(.horizontal, -16)
            }
        }
        .padding(16)
    }

    private func loadRelated() async {
        Task { await EpisodeNames.shared.load(slug: model.anime.slug) }
        do {
            let items = try await API.shared.franchise(of: model.anime)
            withAnimation { related = items }
        } catch {
            log("Связанные тайтлы: \(error.localizedDescription)")
        }
    }

    private var dubMenu: some View {
        Button { showDubs = true } label: {
            PickerChip(icon: "waveform", title: model.current?.team ?? "Озвучка")
        }
        .buttonStyle(.plain)
        .disabled(model.translations.isEmpty)
        // A small popover next to the chip, sized to its rows, not a full menu.
        .popover(isPresented: $showDubs, arrowEdge: .top) {
            DubList(model: model) { showDubs = false }
                .presentationCompactAdaptation(.popover)
        }
    }

    @ViewBuilder
    private var qualityMenu: some View {
        if let t = model.current, t.isNative, t.qualities.count > 1 {
            Button { showQualities = true } label: {
                PickerChip(icon: "sparkles.tv", title: model.quality.map { "\($0)p" } ?? "Качество")
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showQualities, arrowEdge: .top) {
                QualityList(model: model, qualities: t.qualities.map(\.quality)) { showQualities = false }
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    /// Saves the episode on the phone for watching without internet.
    private var downloadButton: some View {
        let item = DownloadManager.shared.item(model.episode.id)
        let available = model.current?.isNative == true
        return Button { showDownload = true } label: {
            DownloadIcon(item: item, available: available)
                .frame(width: 38, height: 38)
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(model.current == nil && item == nil)
        .popover(isPresented: $showDownload, arrowEdge: .top) {
            DownloadPopover(model: model) { showDownload = false }
                .presentationCompactAdaptation(.popover)
        }
        .sensoryFeedback(.success, trigger: item?.state == .done) { _, now in now }
        .accessibilityLabel(DownloadIcon.label(item))
    }

    /// Marks the episode watched or not, here and on the site.
    private var watchedButton: some View {
        Button {
            model.toggleWatched()
        } label: {
            Image(systemName: model.isWatched ? "checkmark.circle.fill" : "checkmark.circle")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(model.isWatched ? Color.accentColor : Color.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 38, height: 38)
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: model.isWatched)
        .accessibilityLabel(model.isWatched ? "Просмотрено, снять отметку" : "Отметить просмотренной")
    }
}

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
        // Up to the rows' height, but the popover may make it shorter (a phone on
        // its side): then the list scrolls from its top instead of being cut off.
        .frame(width: 250)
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
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 12)
                        .frame(height: Self.rowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // The favourite dub: first everywhere, and the one
                    // «Смотрю» in the feed waits for.
                    if t.teamId != nil {
                        let on = TranslationPicker.isFavorite(t)
                        Button { Store.shared.toggleFavorite(t) } label: {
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
            } else if let t = model.current, t.isNative {
                Text("Скачать серию")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .frame(height: 30, alignment: .bottom)
                ForEach(t.qualities.map(\.quality), id: \.self) { q in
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
                Text("Kodik работает как веб-плеер, его серии скачать нельзя. Выберите озвучку из плеера AnimeLib.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
            }
        }
        .padding(.vertical, 6)
        .frame(width: 236, alignment: .leading)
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
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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
        HStack(alignment: .firstTextBaseline) {
            Text("Серии")
                .font(.headline)
            Spacer()
            Button(action: showAll) {
                Text("\(model.episode.number) из \(model.episodes.count) · Все")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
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
            HStack(alignment: .firstTextBaseline) {
                Text("Серии")
                    .font(.headline)
                Spacer()
                Button(action: showAll) {
                    Text("\(model.episode.number) из \(model.episodes.count) · Все")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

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
            Text(ep.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(status(ep, isCurrent: isCurrent, watched: watched))
                .font(.caption)
                .foregroundStyle(.secondary)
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
                Text(ep.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(status(ep, isCurrent: isCurrent, watched: watched))
                    .font(.caption)
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    .lineLimit(2)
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
                    Text("СЕЙЧАС")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4))
                        .padding(6)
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
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
    }

    private func status(_ ep: Episode, isCurrent: Bool, watched: Bool) -> String {
        if isCurrent {
            if model.length > 0 {
                let left = Int((model.length - model.position) / 60)
                return left > 0 ? "Осталось \(left) мин" : "Заканчивается"
            }
            return "Смотрите сейчас"
        }
        if watched { return "✓ Просмотрена" }
        if ep == model.next { return "Следующая" }
        return ep.shownName(in: model.anime.slug) ?? " "
    }
}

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
        Task(priority: .utility) { _ = try? await self.franchise(of: anime) }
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
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14))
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

// MARK: - Pieces

/// A rounded "dropdown" button under the video.
struct PickerChip: View {
    let icon: String
    let title: String
    var showsChevron = true

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .contentShape(Capsule())
    }
}

extension View {
    /// Liquid Glass on iOS 26, a blurred material before that.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }
}

/// Round glass button, like the ones in picture in picture.
struct GlassCircleButton: View {
    let systemImage: String
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .contentShape(Circle())
                .glass(Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Episodes

/// List of episodes that opens on the current one.
struct EpisodePickerSheet: View {
    let model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    private var store: Store { Store.shared }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(model.episodes) { ep in
                    Button {
                        dismiss()
                        Task { await model.load(ep, resume: true) }
                    } label: {
                        row(ep)
                    }
                    .id(ep.id)
                    .listRowBackground(ep == model.episode ? Color.accentColor.opacity(0.16) : nil)
                }
                .listStyle(.plain)
                .task {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    proxy.scrollTo(model.episode.id, anchor: .center)
                }
            }
            .navigationTitle("Серии")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ ep: Episode) -> some View {
        let p = store.progress[ep.id]
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ep.title)
                    .font(.body.weight(ep == model.episode ? .semibold : .regular))
                    .foregroundStyle(ep == model.episode ? Color.accentColor : .primary)
                if let name = ep.shownName(in: model.anime.slug), !name.isEmpty {
                    Text(name)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if DownloadManager.shared.local(ep.id) != nil {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Скачана")
            }
            if ep == model.episode {
                Image(systemName: "play.fill").foregroundStyle(.tint)
            } else if SiteSync.shared.isWatched(ep, slug: model.anime.slug, episodes: model.episodes) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
            } else if let p, p.fraction > 0.02 {
                ProgressView(value: p.fraction)
                    .frame(width: 44)
                    .tint(.accentColor)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Kodik's own web player, embedded in a small page on the site's address,
/// the same way the site does it. Its messages give the playback time, so
/// "Продолжить" works for Kodik too.
struct KodikView: UIViewRepresentable {
    let url: URL
    let model: PlayerModel

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var loaded: URL?
        let model: PlayerModel
        var resumed = false

        init(model: PlayerModel) { self.model = model }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // Keep ads and pop-ups out: only the player's own frames may navigate.
            if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false {
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let key = body["key"] as? String else { return }
            let value = (body["value"] as? NSNumber)?.doubleValue
                ?? ((body["value"] as? [String: Any])?["time"] as? NSNumber)?.doubleValue
            switch key {
            case "kodik_player_time_update":
                if let value { model.kodikTime(value) }
            case "kodik_player_duration_update":
                if let value {
                    model.kodikDuration(value)
                    resumeIfNeeded(message.webView)
                }
            case "kodik_player_video_ended":
                model.kodikEnded()
            default:
                break
            }
        }

        private func resumeIfNeeded(_ web: WKWebView?) {
            guard !resumed, let at = model.kodikResume, at > 10, let web else { return }
            resumed = true
            model.kodikResume = nil
            log("Kodik: продолжаю с \(Int(at)) с")
            web.evaluateJavaScript("kodikSeek(\(Int(at)))", completionHandler: nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        // Off: when Kodik's video starts, iOS opens it in the system player,
        // the same one the AnimeLib player uses.
        cfg.allowsInlineMediaPlayback = false
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.userContentController.add(WeakMessageHandler(context.coordinator), name: "kodik")
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.customUserAgent = Config.userAgent
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        load(web, context)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        if context.coordinator.loaded != url { load(web, context) }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "kodik")
    }

    private func load(_ web: WKWebView, _ context: Context) {
        context.coordinator.loaded = url
        context.coordinator.resumed = false
        let src = url.absoluteString
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        let html = """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <meta name="referrer" content="origin">
        <style>html,body{margin:0;padding:0;height:100%;background:#000;overflow:hidden}iframe{border:0;width:100%;height:100%}</style>
        </head><body>
        <iframe id="k" src="\(src)" allow="autoplay; fullscreen; picture-in-picture" allowfullscreen></iframe>
        <script>
        window.addEventListener('message', function (e) {
          var d = e.data;
          if (typeof d === 'string') { try { d = JSON.parse(d); } catch (_) { return; } }
          if (d && typeof d.key === 'string' && d.key.indexOf('kodik_player') === 0) {
            window.webkit.messageHandlers.kodik.postMessage({ key: d.key, value: d.value === undefined ? null : d.value });
          }
        });
        function kodikSeek(s) {
          document.getElementById('k').contentWindow.postMessage({ key: 'kodik_player_api', value: { method: 'seek', seconds: s } }, '*');
        }
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: Prefs.site + "/"))
    }
}

/// WKUserContentController keeps its handlers strongly; this breaks the cycle.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
