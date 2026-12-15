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
    @State private var openRelated: RelatedTitle?
    @State private var showDubs = false
    @State private var showQualities = false
    @State private var showDownload = false
    @Environment(\.verticalSizeClass) private var vSize

    private var auth: Auth { Auth.shared }
    private var nowPlaying: NowPlaying { NowPlaying.shared }
    /// The shrunk player always keeps the upright layout.
    private var landscape: Bool { vSize == .compact && nowPlaying.expanded }

    var body: some View {
        VStack(spacing: 0) {
            video
                // Shrinks into the small window as the screen is swiped down;
                // the small window's buttons ride on it the whole way.
                .modifier(PlayerCardReader(model: model))
                .zIndex(1)
            if !landscape {
                ScrollView {
                    info
                }
                .scrollIndicators(.hidden)
                // Everything under the video fades away on the way down.
                .modifier(PlayerGeometryReader(part: .info))
            }
        }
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
        .sheet(item: $openRelated) { r in
            RelatedTitleSheet(anime: r.anime)
        }
    }

    // MARK: Video

    private var isNative: Bool { model.mode == .native }

    private var video: some View {
        ZStack {
            Color.black
            // The same video under the system player: picture in picture
            // starts from this layer.
            PlayerLayerView(player: model.player, pip: true)
                .opacity(isNative ? 1 : 0)
            SystemPlayer(model: model, canCollapse: !landscape, controls: nowPlaying.expanded)
                .opacity(isNative ? 1 : 0)
                .allowsHitTesting(isNative)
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
        .overlay(alignment: .bottomTrailing) {
            if let part = model.activeSkip, !model.skipsByItself(part), isNative, nowPlaying.expanded {
                Button {
                    model.skip(part)
                } label: {
                    Label(part.title, systemImage: "forward.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .glass(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 14)
                .padding(.bottom, 64)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        // A thin line on the video's lower edge, as in YouTube: what was
        // watched, and the parts to skip in colour.
        .overlay(alignment: .bottom) {
            if isNative, !landscape, nowPlaying.expanded, model.length > 0 {
                SkipStrip(model: model)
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
        // Kodik, loading and messages: the system player catches the swipe itself.
        .simultaneousGesture(isNative || landscape ? nil : collapseDrag)
    }

    /// Swipe down, as in YouTube, to shrink the player into the corner.
    private var collapseDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in
                guard v.translation.height > abs(v.translation.width) else { return }
                nowPlaying.dragChanged(v.translation.height)
            }
            .onEnded { v in
                nowPlaying.dragEnded(v.translation.height, velocity: v.velocity.height)
            }
    }

    // MARK: Info under the video

    private var episodeLine: String {
        var line = model.episode.label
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

            CommentsPreview(episode: model.episode) { showComments = true }

            if model.episodes.count > 1 {
                EpisodeStrip(model: model) { showEpisodes = true }
                    .padding(.horizontal, -16)
            }

            if !related.isEmpty {
                RelatedRow(items: related) { r in
                    model.player.pause()
                    openRelated = r
                }
                .padding(.horizontal, -16)
            }
        }
        .padding(16)
    }

    private func loadRelated() async {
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
        .frame(width: 250, height: height)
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
                        Text(TranslationPicker.isFavorite(t) ? "★ \(t.team)" : t.team)
                            .font(.body)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: Self.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
        case .waiting: return "Скоро начнётся"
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

// MARK: - System player

/// The iOS player itself (the same one Safari shows): volume, speed,
/// subtitles, picture in picture, AirPlay and full screen come from the system.
struct SystemPlayer: UIViewControllerRepresentable {
    let model: PlayerModel
    var canCollapse = true
    /// The system buttons show only on the open screen, not in the small window.
    var controls = true

    func makeCoordinator() -> SystemPlayerCoordinator { SystemPlayerCoordinator(model: model) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = model.player
        // Picture in picture is run by PiPManager, which can also end it
        // when the app is opened again; the system player can't.
        vc.allowsPictureInPicturePlayback = false
        vc.canStartPictureInPictureAutomaticallyFromInline = false
        vc.entersFullScreenWhenPlaybackBegins = false
        vc.exitsFullScreenWhenPlaybackEnds = false
        // The «Сейчас играет» card is published by SystemNowPlaying, only when
        // the app is in the background; the system player never does it.
        vc.updatesNowPlayingInfoCenter = false
        vc.videoGravity = .resizeAspect
        vc.view.backgroundColor = .black
        context.coordinator.controller = vc

        // A downward swipe on the video shrinks the player (the system
        // controls keep their own taps and the scrubber its sideways drag).
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(SystemPlayerCoordinator.pan(_:)))
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        vc.view.addGestureRecognizer(pan)

        // Subtitles from the site are separate files, so they are drawn over
        // the video here; this layer goes to full screen with the video.
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 1
        label.layer.shadowRadius = 2
        label.layer.shadowOffset = .zero
        label.isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        if let overlay = vc.contentOverlayView {
            overlay.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                label.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -16),
                label.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -14),
            ])
        }
        model.subtitleSink = { [weak label] text in
            label?.text = text
            label?.isHidden = text == nil
        }

        // The system full screen can't show the app's own views, so its skip
        // button lives in the same layer as the subtitles.
        vc.delegate = context.coordinator
        if let overlay = vc.contentOverlayView {
            let button = UIButton(configuration: SystemPlayerCoordinator.skipLook(""))
            button.isHidden = true
            button.translatesAutoresizingMaskIntoConstraints = false
            button.addAction(UIAction { [weak coordinator = context.coordinator] _ in
                coordinator?.skipTapped()
            }, for: .touchUpInside)
            overlay.addSubview(button)
            NSLayoutConstraint.activate([
                button.trailingAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.trailingAnchor, constant: -20),
                button.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -96),
            ])
            context.coordinator.skipButton = button
        }
        model.skipSink = { [weak coordinator = context.coordinator] _ in
            coordinator?.refreshSkip()
        }
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== model.player { vc.player = model.player }
        context.coordinator.canCollapse = canCollapse
        if vc.showsPlaybackControls != controls { vc.showsPlaybackControls = controls }
    }
}

/// Catches the swipe down on the system player.
final class SystemPlayerCoordinator: NSObject, UIGestureRecognizerDelegate, AVPlayerViewControllerDelegate {
    let model: PlayerModel
    var controller: AVPlayerViewController?
    var canCollapse = true
    var skipButton: UIButton?
    private var inFullScreen = false

    init(model: PlayerModel) { self.model = model }

    static func skipLook(_ title: String) -> UIButton.Configuration {
        var c = UIButton.Configuration.filled()
        c.baseBackgroundColor = UIColor(white: 0.18, alpha: 0.78)
        c.baseForegroundColor = .white
        c.cornerStyle = .capsule
        c.image = UIImage(systemName: "forward.fill")
        c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        c.imagePadding = 6
        c.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        var t = AttributedString(title)
        t[AttributeScopes.UIKitAttributes.FontAttribute.self] = UIFont.systemFont(ofSize: 15, weight: .semibold)
        c.attributedTitle = t
        return c
    }

    /// Shows the skip button only in the system full screen; elsewhere the
    /// app's own button is on the video.
    func refreshSkip() {
        MainActor.assumeIsolated {
            guard let button = skipButton else { return }
            let part = model.activeSkip
            let show = inFullScreen && model.mode == .native && part.map { !model.skipsByItself($0) } == true
            if let part { button.configuration = Self.skipLook(part.title) }
            guard button.isHidden == show else { return }
            if show {
                button.alpha = 0
                button.isHidden = false
                UIView.animate(withDuration: 0.25) { button.alpha = 1 }
            } else {
                UIView.animate(withDuration: 0.25, animations: { button.alpha = 0 }) { _ in
                    button.isHidden = true
                }
            }
        }
    }

    func skipTapped() {
        MainActor.assumeIsolated {
            guard let part = model.activeSkip else { return }
            log("Пропуск кнопкой в полном экране: \(part.kind.rawValue)")
            model.skip(part)
        }
    }

    func playerViewController(_ playerViewController: AVPlayerViewController, willBeginFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            guard let self, !context.isCancelled else { return }
            self.inFullScreen = true
            self.refreshSkip()
        }
    }

    func playerViewController(_ playerViewController: AVPlayerViewController, willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            guard let self, !context.isCancelled else { return }
            self.inFullScreen = false
            self.refreshSkip()
        }
    }

    @objc func pan(_ g: UIPanGestureRecognizer) {
        let dy = g.translation(in: g.view?.window).y
        MainActor.assumeIsolated {
            switch g.state {
            case .began:
                // The system buttons would shrink along with the video.
                controller?.showsPlaybackControls = false
            case .changed:
                NowPlaying.shared.dragChanged(dy)
            case .ended:
                NowPlaying.shared.dragEnded(dy, velocity: g.velocity(in: g.view?.window).y)
                if NowPlaying.shared.expanded { controller?.showsPlaybackControls = true }
            case .cancelled, .failed:
                NowPlaying.shared.dragEnded(0, velocity: 0)
                if NowPlaying.shared.expanded { controller?.showsPlaybackControls = true }
            default:
                break
            }
        }
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard canCollapse, let pan = g as? UIPanGestureRecognizer, let view = pan.view,
              let window = view.window else { return false }
        // Not in the system full screen, where its own swipe closes full screen.
        guard view.bounds.height < window.bounds.height * 0.6 else { return false }
        let v = pan.velocity(in: view)
        return v.y > 0 && v.y > abs(v.x) * 1.5
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

// MARK: - Episode row

/// YouTube-style row of episodes with frames, scrolled to the one playing.
struct EpisodeStrip: View {
    let model: PlayerModel
    let showAll: () -> Void

    private var sync: SiteSync { SiteSync.shared }
    private var watchLine: Int? { sync.watchedLine(slug: model.anime.slug, episodes: model.episodes) }

    var body: some View {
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
                    .padding(.horizontal, 16)
                }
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
        let fraction: Double? = isCurrent
            ? (model.length > 0 ? model.position / model.length : nil)
            : Store.shared.progress[ep.id].flatMap { $0.watched ? nil : $0.fraction }
        return VStack(alignment: .leading, spacing: 6) {
            EpisodeThumb(episodeId: ep.id, fallback: model.anime.cover)
                .frame(width: 252, height: 142)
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
        return ep.name ?? " "
    }
}

// MARK: - Other seasons

struct RelatedTitle: Identifiable, Hashable, Codable {
    let label: String
    let anime: Anime
    var isCurrent = false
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
        var seen = Set<String>()
        return d.array.compactMap { r -> RelationLink? in
            let m = r["media"]
            let isAnime = m["model"].string == "anime" || m["site"].int == Config.siteId
            guard isAnime, let anime = Anime(m), anime.slug != slug else { return nil }
            let label = r["related_type"]["label"].string ?? ""
            let id = r["related_type"]["id"].int
            // The site sends some links twice.
            guard seen.insert("\(label)|\(anime.slug)").inserted else { return nil }
            let kind: RelationLink.Kind = id == 3 || label == "Предыстория" ? .prequel
                : id == 4 || label == "Продолжение" ? .sequel : .other
            return RelationLink(kind: kind, label: label, anime: anime)
        }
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
            return RelatedTitle(label: label, anime: a, isCurrent: a.slug == anime.slug)
        }
        if result.count == 1 { result = [] }
        result += others.filter { titles[$0.anime.slug] == nil }
        log("Сезоны \(anime.slug): в цепочке \(chain.count), другое связанное \(others.count)")
        await FranchiseCache.shared.set(anime.slug, result)
        return result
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
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("franchise.json")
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

struct RelatedRow: View {
    let items: [RelatedTitle]
    let open: (RelatedTitle) -> Void

    private var hasSeasons: Bool { items.contains(where: \.isCurrent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(hasSeasons ? "Все сезоны" : "Связанное")
                .font(.headline)
                .padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(items) { r in
                            Button { open(r) } label: { card(r) }
                                .buttonStyle(.plain)
                                .disabled(r.isCurrent)
                                .id(r.id)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .task(id: items.count) {
                    guard let cur = items.first(where: \.isCurrent) else { return }
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    proxy.scrollTo(cur.id, anchor: .center)
                }
            }
        }
    }

    private func card(_ r: RelatedTitle) -> some View {
        HStack(spacing: 10) {
            CoverView(url: r.anime.thumb ?? r.anime.cover, cornerRadius: 6)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.anime.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(r.isCurrent ? [r.label, "смотрите сейчас"].filter { !$0.isEmpty }.joined(separator: " · ")
                     : [r.label, r.anime.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(r.isCurrent ? Color.accentColor : .secondary)
                    .lineLimit(1)
            }
            .frame(width: 130, alignment: .leading)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            if r.isCurrent {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
    }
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
                if let name = ep.name, !name.isEmpty {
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

// MARK: - Opening and ending map

/// Under the player: what was found to skip (or why nothing), and where it
/// is in the episode: the opening, the ending and the dub studio's splash
/// as coloured parts of a thin line, with the current spot on it.
struct SkipStrip: View {
    let model: PlayerModel

    static func color(_ kind: SkipSegment.Kind) -> Color {
        switch kind {
        case .intro, .outro: return .teal
        case .opening: return .accentColor
        case .ending: return .orange
        }
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let length = max(model.length, 1)
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.22))
                Rectangle()
                    .fill(Color.white.opacity(0.6))
                    .frame(width: w * CGFloat(min(1, max(0, model.position / length))))
                ForEach(model.skips, id: \.self) { s in
                    Rectangle()
                        .fill(Self.color(s.kind))
                        .frame(width: max(2, w * CGFloat((s.to - s.from) / length)))
                        .offset(x: w * CGFloat(max(0, s.from) / length))
                }
            }
        }
        .frame(height: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.25), value: model.skips)
    }
}
