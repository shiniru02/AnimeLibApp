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
    @State private var showSkips = false
    @State private var related: [RelatedTitle] = []
    @State private var showDubs = false
    @State private var showQualities = false
    @State private var showDownload = false
    @State private var controlsShown = false
    /// Taps by the video's edge move the time: the line stays without them.
    @State private var holdsLine = false
    private var lineShown: Bool { controlsShown || holdsLine }
    /// In full screen the line stays over the buttons while it fades out
    /// after them. Turned into full screen without the buttons, it keeps to
    /// the video's edge, so it doesn't slide across the picture.
    @State private var lineRaised = false
    /// Runs along with the line's fade, only to tell when it has ended.
    @State private var lineFade: Double = 1
    /// Counts the line's fades: only the last one's end counts.
    @State private var lineFades = 0
    @Environment(\.verticalSizeClass) private var vSize
    @Environment(\.horizontalSizeClass) private var hSize
    @State private var width: CGFloat = 0
    @State private var height: CGFloat = 0
    /// iPad: comments or the seasons open in the column beside the video, as in YouTube.
    @State private var railPanel: RailPanel?
    @State private var showSeasons = false
    /// iPad: the height of the strip with the clock, as it is when shown.
    @State private var clockStrip = PlayerWindow.keyWindow()?.safeAreaInsets.top ?? 0

    private enum RailPanel { case comments, seasons, skips }

    private var auth: Auth { Auth.shared }
    private var nowPlaying: NowPlaying { NowPlaying.shared }
    /// The shrunk player always keeps the upright layout.
    private var landscape: Bool { nowPlaying.expanded && (vSize == .compact || nowPlaying.padFullScreen) }
    /// A wide iPad screen gets a column on the right, as YouTube does.
    private var railWidth: CGFloat {
        hSize == .regular && !landscape && width >= 900 && width > height ? min(420, (width * 0.34).rounded()) : 0
    }
    private var wide: Bool { railWidth > 0 }
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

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
        // The clock comes back at once as full screen is left, and pushed
        // the video down before it went up (2.57.13): on an iPad the room
        // for it is the player's own and moves along with the video.
        .padding(.top, pad && !landscape ? clockStrip : 0)
        .ignoresSafeArea(.container, edges: pad ? .top : [])
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { if pad, !landscape { clockStrip = $0 } }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { width = $0.width; height = $0.height }
        .onChange(of: railWidth, initial: true) { _, w in nowPlaying.railWidth = w }
        .onChange(of: model.episode.id) { _, _ in
            if railPanel == .comments { railPanel = nil }
            showComments = false
        }
        // The panel under the video has nowhere to go in full screen or beside the column.
        .onChange(of: landscape || wide) { _, gone in if gone { showComments = false } }
        .background {
            (landscape ? Color.black : Color(uiColor: .systemBackground))
                .modifier(PlayerGeometryReader(part: .backdrop))
                .ignoresSafeArea()
        }
        .background(TurnWatcher().frame(width: 0, height: 0))
        .statusBarHidden(landscape)
        .persistentSystemOverlays(landscape ? .hidden : .automatic)
        .task { await model.start() }
        .task { await loadRelated() }
        .task { await Fillers.shared.load(model.anime) }
        .onAppear {
            nowPlaying.screenUp = true
            model.screenAppeared()
            #if DEBUG
            // UI tests only: the turn into full screen slowed, so its middle can be looked at.
            if ProcessInfo.processInfo.arguments.contains("-UITestSlowTurn") {
                PlayerWindow.keyWindow()?.layer.speed = 0.1
            }
            #endif
        }
        .onDisappear { nowPlaying.screenUp = false }
        .sheet(isPresented: $showLogin, onDismiss: {
            if auth.isLoggedIn { Task { await model.load(model.episode, resume: true) } }
        }) {
            LoginView().solidSheet()
        }
        .sheet(isPresented: $showEpisodes) {
            EpisodePickerSheet(model: model).solidSheet()
        }
        .sheet(isPresented: $showSkips) {
            SkipsList(model: model)
                // As tall as the list needs, no taller.
                .presentationDetents([.height(SkipsList.height(model))])
                .solidSheet()
        }
        .sheet(isPresented: $showSeasons) {
            SeasonsList(items: related, onOpen: openTitle).solidSheet()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.screen")
    }

    /// The column on the right on a wide iPad: the episodes, or the comments
    /// or seasons opened from under the video.
    private var rail: some View {
        ZStack {
            if model.fixDraft != nil {
                ScrollView {
                    SkipFixPanel(model: model).padding(16)
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if railPanel == .comments {
                CommentsSheet(episode: model.episode, animeId: model.animeId, title: model.anime.title) {
                    withAnimation(.spring(duration: 0.35, bounce: 0)) { railPanel = nil }
                }
                .id(model.episode.id)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if railPanel == .skips {
                SkipsList(model: model) {
                    withAnimation(.spring(duration: 0.35, bounce: 0)) { railPanel = nil }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if railPanel == .seasons {
                SeasonsList(items: related, onOpen: openTitle) {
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
                ZStack {
                    ScrollView {
                        info
                    }
                    .scrollIndicators(.hidden)
                    // As on YouTube: the comments take the place under the
                    // video, which goes on playing above them.
                    // Setting a mark by hand: where the text is, as the
                    // comments (on a wide iPad in the column).
                    if !wide, model.fixDraft != nil {
                        ScrollView {
                            SkipFixPanel(model: model).padding(16)
                        }
                        .background(Color(uiColor: .systemBackground))
                        .transition(.move(edge: .bottom))
                        .zIndex(2)
                    }
                    if showComments {
                        CommentsSheet(episode: model.episode, animeId: model.animeId, title: model.anime.title) {
                            withAnimation(.spring(duration: 0.35, bounce: 0)) { showComments = false }
                        }
                        .id(model.episode.id)
                        .background(Color(uiColor: .systemBackground))
                        .transition(.move(edge: .bottom))
                        // On the way out too it stays over the text under the video.
                        .zIndex(1)
                    }
                }
                .clipped()
                .animation(.spring(duration: 0.35, bounce: 0), value: model.fixDraft != nil)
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
            #if DEBUG
            // UI tests only: a light still picture under the buttons.
            if ProcessInfo.processInfo.arguments.contains("-UITestLightVideo") { Color(white: 0.9) }
            #endif
            switch model.mode {
            case .loading:
                ProgressView().tint(.white).controlSize(.large)
            case .native:
                EmptyView()
            case .message(let text):
                VStack(spacing: 12) {
                    Image(systemName: "play.slash")
                        .font(.largeTitle)
                    Text(text)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    if model.kodikRetrySpot != nil {
                        Button("Повторить") { Task { await model.retryKodik() } }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("player.retry")
                    } else if !auth.isLoggedIn {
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
                PlayerControls(model: model, landscape: landscape, shown: $controlsShown, holdsLine: $holdsLine) {
                    nowPlaying.collapse()
                }
            }
        }
        // Setting a mark by hand in landscape: over the bottom of the video,
        // which goes on playing above it.
        .overlay(alignment: .bottomTrailing) {
            if landscape, model.fixDraft != nil {
                SkipFixPanel(model: model, compact: true)
                    .frame(maxWidth: 520)
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0), value: model.fixDraft != nil)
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
        // UI tests measure the line against the video's own frame.
        .overlay {
            if API.fixtures {
                Color.clear
                    .accessibilityElement()
                    .accessibilityIdentifier("player.video")
                    .allowsHitTesting(false)
            }
        }
        #if DEBUG
        // UI tests only: a plain plate stands for the picture, so the line
        // is seen against the video's own edge.
        .overlay {
            if ProcessInfo.processInfo.arguments.contains("-UITestPlainVideo") {
                Color(white: 0.75).allowsHitTesting(false)
            }
        }
        #endif
        // A thin line on the video's lower edge, as in YouTube: what was
        // watched, the parts to skip in colour, and seeking.
        .overlay(alignment: .bottom) {
            // Full screen: the line goes away with the buttons. It is only
            // faded, never taken away, so it rides with the video into full
            // screen and back whether the buttons are shown or not.
            if isNative, model.length > 0 {
                let shown = !landscape || lineShown || model.isScrubbing
                let raised = landscape && (lineShown || model.isScrubbing || lineRaised)
                PlayerScrubber(model: model, landscape: landscape, controlsShown: lineShown)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Полоса просмотра")
                    .accessibilityValue(!shown ? "скрыта" : controlsShown ? "с кнопками" : "видна")
                    .accessibilityIdentifier("player.line")
                    // The fade alone: a turn without the buttons changes
                    // `shown` too, and the line's length then got its own
                    // curve and left the video's edge (2.57.1). Never quite
                    // zero: a line not drawn at all came back where the turn
                    // ends, ahead of the video.
                    .animation(.easeInOut(duration: ControlsFade.seconds * 1.25)) { $0.opacity(shown ? 1 : 0.002) }
                    .allowsHitTesting(shown)
                    // Below the fade: it moves up or down at once, never
                    // sliding while it fades. Turned with the buttons on, it
                    // stands over them at once, as in 2.55; turned without
                    // them, it keeps to the video's edge and fades there.
                    .padding(.horizontal, raised ? 44 : 0)
                    .padding(.bottom, raised ? 26 : 0)
                    // Drawn, though never seen: an empty plate's fade ended
                    // at once, and the line dropped before it faded (2.59.7).
                    .background { Color.black.opacity(lineFade * 0.001) }
                    .onAppear { lineRaised = landscape && lineShown }
                    .onChange(of: lineShown) { _, now in
                        if now { lineRaised = landscape; lineFade = 1; lineFades += 1; return }
                        // Faded away, it goes back to the video's edge unseen:
                        // full screen left without the buttons, it came up
                        // where it had stood over them (2.57.14).
                        lineFades += 1
                        let fade = lineFades
                        withAnimation(.easeInOut(duration: ControlsFade.seconds * 1.25)) { lineFade = 0 } completion: {
                            if fade == lineFades, !lineShown, landscape { lineRaised = false }
                        }
                    }
                    .onChange(of: landscape) { _, now in lineRaised = now && lineShown }
                    .modifier(PlayerGeometryReader(part: .line))
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let notice = model.notice, nowPlaying.expanded {
                Text(notice)
                    .font(.footnote.weight(.semibold))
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
        // An iPad's top is the player's own already (see `clockStrip`): let go
        // of here too, the video dropped as full screen began (2.57.14).
        .ignoresSafeArea(edges: landscape ? (pad ? [.horizontal, .bottom] : .all) : [])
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
        model.episode.shownLabel(in: model.anime.slug)
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Button { openTitle(model.anime) } label: {
                        Text(model.anime.title)
                            .font(.title3.bold())
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Открыть страницу тайтла")
                    .accessibilityIdentifier("player.title")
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
                            Text("Откроется плеер AnimeLib и место с сайта.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // The skips and the seasons side by side, two halves of one row.
            HStack(alignment: .top, spacing: 10) {
                SkipsPreview(model: model) {
                    if wide {
                        withAnimation(.spring(duration: 0.35, bounce: 0)) { railPanel = .skips }
                    } else {
                        showSkips = true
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

            // Below everything, as on YouTube: the first comment, the rest on a tap.
            CommentsPreview(episode: model.episode) {
                if wide {
                    withAnimation(.spring(duration: 0.35, bounce: 0)) { railPanel = .comments }
                } else {
                    withAnimation(.spring(duration: 0.35, bounce: 0)) { showComments = true }
                }
            }
        }
        .padding(16)
    }

    /// The title's page in the tab under the player, which shrinks into the
    /// small window and goes on playing.
    private func openTitle(_ anime: Anime) {
        TabRouter.shared.open(anime, animated: false)
        nowPlaying.collapse()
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
        if model.current != nil, model.qualityChoices.count > 1 {
            Button { showQualities = true } label: {
                PickerChip(icon: "sparkles.tv", title: model.quality.map { "\($0)p" } ?? "Качество")
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showQualities, arrowEdge: .top) {
                QualityList(model: model, qualities: model.qualityChoices) { showQualities = false }
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    /// Saves the episode on the phone for watching without internet.
    private var downloadButton: some View {
        let item = DownloadManager.shared.item(model.episode.id)
        let available = !model.qualityChoices.isEmpty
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
