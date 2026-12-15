import AVKit
import SwiftUI
import WebKit

struct PlayerScreen: View {
    @State private var model: PlayerModel
    @State private var showLogin = false
    @State private var showEpisodes = false
    @State private var showComments = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var vSize

    init(anime: Anime, episodes: [Episode], start: Episode) {
        _model = State(initialValue: PlayerModel(anime: anime, episodes: episodes, episode: start))
    }

    private var auth: Auth { Auth.shared }
    private var landscape: Bool { vSize == .compact }

    var body: some View {
        VStack(spacing: 0) {
            video
            if !landscape {
                ScrollView {
                    info
                }
                .scrollIndicators(.hidden)
            }
        }
        .background(landscape ? Color.black : Color(uiColor: .systemBackground))
        .statusBarHidden(landscape)
        .persistentSystemOverlays(landscape ? .hidden : .automatic)
        .task { await model.start() }
        .onAppear { model.screenAppeared() }
        .onDisappear { model.screenDisappeared() }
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
    }

    // MARK: Video

    private var isNative: Bool { model.mode == .native }

    private var video: some View {
        ZStack {
            Color.black
            // Always in place, so picture in picture survives episode changes.
            PlayerSurface(model: model)
                .opacity(isNative ? 1 : 0)
            switch model.mode {
            case .loading:
                ProgressView().tint(.white).controlSize(.large)
            case .native:
                NativeControls(model: model, landscape: landscape,
                               onClose: { dismiss() }, onFullScreen: toggleOrientation)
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
        .overlay(alignment: .topLeading) {
            if !isNative {
                GlassCircleButton(systemImage: "chevron.down") { dismiss() }
                    .padding(12)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if model.inOpening && !Prefs.skipOpening && isNative {
                Button {
                    model.skipOpening()
                } label: {
                    Label("Пропустить опенинг", systemImage: "forward.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .glass(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 14)
                .padding(.bottom, 70)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .overlay(alignment: .top) {
            if let notice = model.notice {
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
        .animation(.easeInOut(duration: 0.25), value: model.inOpening)
        .animation(.easeInOut(duration: 0.25), value: model.notice)
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: landscape ? .infinity : nil)
        .ignoresSafeArea(edges: landscape ? .all : [])
    }

    private func toggleOrientation() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let target: UIInterfaceOrientationMask = landscape ? .portrait : .landscapeRight
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { error in
            log("Поворот экрана: \(error.localizedDescription)")
        }
    }

    // MARK: Info under the video

    private var info: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.anime.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                Text(model.episode.label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .contentTransition(.opacity)
            }

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    if model.episodes.count > 1 {
                        Button { showEpisodes = true } label: {
                            PickerChip(icon: "list.number", title: "\(model.episode.title) из \(model.episodes.count)")
                        }
                        .buttonStyle(.plain)
                    }
                    dubMenu
                    qualityMenu
                    if let t = model.current, t.isNative, !t.subtitles.isEmpty {
                        Button {
                            model.subtitlesOn.toggle()
                        } label: {
                            PickerChip(icon: model.subtitlesOn ? "captions.bubble.fill" : "captions.bubble",
                                       title: model.subtitlesOn ? "Субтитры" : "Без субтитров", showsChevron: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)

            HStack(spacing: 10) {
                Button {
                    Task { await model.goPrevious() }
                } label: {
                    Label(model.previous?.title ?? "Назад", systemImage: "backward.end.fill")
                        .frame(maxWidth: .infinity)
                }
                .disabled(model.previous == nil)
                Button {
                    Task { await model.goNext() }
                } label: {
                    Label(model.next?.title ?? "Дальше", systemImage: "forward.end.fill")
                        .frame(maxWidth: .infinity)
                }
                .disabled(model.next == nil)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .font(.subheadline.weight(.medium))

            if !auth.isLoggedIn {
                Button { showLogin = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.title2)
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Войти в AnimeLib")
                                .font(.subheadline.weight(.semibold))
                            Text("Плеер AnimeLib с выбором озвучки работает после входа.")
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
        }
        .padding(16)
    }

    private var dubMenu: some View {
        Menu {
            if !model.nativeTranslations.isEmpty {
                Section("Плеер AnimeLib") {
                    ForEach(model.nativeTranslations) { dubButton($0) }
                }
            }
            if !model.kodikTranslations.isEmpty {
                Section("Kodik") {
                    ForEach(model.kodikTranslations) { dubButton($0) }
                }
            }
        } label: {
            PickerChip(icon: "waveform", title: model.current?.team ?? "Озвучка")
        }
        .disabled(model.translations.isEmpty)
    }

    private func dubButton(_ t: Translation) -> some View {
        Button {
            Task { await model.select(t) }
        } label: {
            let name = TranslationPicker.isFavorite(t) ? "★ \(t.team)" : t.team
            if t == model.current {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
            Text(t.detail)
        }
    }

    @ViewBuilder
    private var qualityMenu: some View {
        if let t = model.current, t.isNative, t.qualities.count > 1 {
            Menu {
                ForEach(t.qualities, id: \.quality) { q in
                    Button {
                        Task { await model.setQuality(q.quality) }
                    } label: {
                        if model.quality == q.quality {
                            Label("\(q.quality)p", systemImage: "checkmark")
                        } else {
                            Text("\(q.quality)p")
                        }
                    }
                }
            } label: {
                PickerChip(icon: "sparkles.tv", title: model.quality.map { "\($0)p" } ?? "Качество")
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

/// AirPlay button in the same round glass.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .tintColor
        v.prioritizesVideoDevices = true
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Native player

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// The video itself, with picture in picture.
struct PlayerSurface: UIViewRepresentable {
    let model: PlayerModel

    func makeCoordinator() -> PictureInPictureCoordinator { PictureInPictureCoordinator(model: model) }

    func makeUIView(context: Context) -> PlayerLayerView {
        let v = PlayerLayerView()
        v.backgroundColor = .black
        v.playerLayer.player = model.player
        v.playerLayer.videoGravity = .resizeAspect
        context.coordinator.view = v
        if AVPictureInPictureController.isPictureInPictureSupported(),
           let pip = AVPictureInPictureController(playerLayer: v.playerLayer) {
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            pip.delegate = context.coordinator
            model.pipController = pip
            context.coordinator.observe(pip)
        } else {
            log("Картинка в картинке недоступна на этом устройстве")
        }
        return v
    }

    func updateUIView(_ v: PlayerLayerView, context: Context) {
        if v.playerLayer.player !== model.player { v.playerLayer.player = model.player }
    }
}

/// Not tied to the main actor in its declaration: AVKit may or may not mark
/// this delegate so, and its calls always arrive on the main thread.
final class PictureInPictureCoordinator: NSObject, AVPictureInPictureControllerDelegate {
    let model: PlayerModel
    var view: UIView?
    private var possible: NSKeyValueObservation?

    init(model: PlayerModel) { self.model = model }

    func observe(_ pip: AVPictureInPictureController) {
        let model = self.model
        possible = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { p, _ in
            let value = p.isPictureInPicturePossible
            Task { @MainActor in model.pipPossible = value }
        }
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            model.inPictureInPicture = true
            // Keep the video alive even if the player screen is closed.
            PictureInPictureKeeper.shared.hold(self)
        }
        log("Картинка в картинке: старт")
    }

    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated {
            model.inPictureInPicture = false
            PictureInPictureKeeper.shared.release(self)
        }
        log("Картинка в картинке не запустилась: \(error.localizedDescription)")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            model.pictureInPictureStopped()
            PictureInPictureKeeper.shared.release(self)
        }
        log("Картинка в картинке: стоп")
    }

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        let open = MainActor.assumeIsolated { !model.isScreenClosed }
        completionHandler(open)
    }
}

/// Holds the video while picture in picture runs, so closing the player
/// screen doesn't stop the floating video.
@MainActor
final class PictureInPictureKeeper {
    static let shared = PictureInPictureKeeper()
    private var held: [PictureInPictureCoordinator] = []

    func hold(_ c: PictureInPictureCoordinator) {
        if !held.contains(where: { $0 === c }) { held.append(c) }
    }

    func release(_ c: PictureInPictureCoordinator) {
        held.removeAll { $0 === c }
    }
}

/// Glass controls over the video: close, AirPlay, picture in picture,
/// full screen, ±10 s, play/pause and the timeline. Double tap seeks.
struct NativeControls: View {
    let model: PlayerModel
    let landscape: Bool
    let onClose: () -> Void
    let onFullScreen: () -> Void

    @State private var visible = true
    @State private var scrub: Double?
    @State private var hideTask: Task<Void, Never>?
    @State private var seekFlash: Int?

    var body: some View {
        ZStack {
            Color.black.opacity(visible ? 0.3 : 0.001)
            HStack(spacing: 0) {
                tapArea(-10)
                tapArea(10)
            }

            if let flash = seekFlash {
                Label(flash < 0 ? "−10 с" : "+10 с", systemImage: flash < 0 ? "gobackward" : "goforward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glass(Capsule())
                    .frame(maxWidth: .infinity, alignment: flash < 0 ? .leading : .trailing)
                    .padding(.horizontal, 40)
                    .transition(.opacity)
            }

            if visible {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        GlassCircleButton(systemImage: landscape ? "xmark" : "chevron.down", action: onClose)
                        Spacer()
                        AirPlayButton()
                            .frame(width: 44, height: 44)
                            .glass(Circle())
                        if model.pipPossible {
                            GlassCircleButton(systemImage: "pip.enter") { model.startPictureInPicture() }
                        }
                        GlassCircleButton(systemImage: landscape ? "arrow.down.right.and.arrow.up.left"
                                                                 : "arrow.up.left.and.arrow.down.right",
                                          action: onFullScreen)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: landscape ? 56 : 36) {
                        GlassCircleButton(systemImage: "gobackward.10", size: landscape ? 56 : 48) { seek(-10) }
                        GlassCircleButton(systemImage: model.isPlaying ? "pause.fill" : "play.fill",
                                          size: landscape ? 76 : 64) {
                            model.togglePlay()
                            scheduleHide()
                        }
                        GlassCircleButton(systemImage: "goforward.10", size: landscape ? 56 : 48) { seek(10) }
                    }
                    Spacer(minLength: 0)
                    timeline
                }
                .padding(landscape ? 24 : 10)
                .transition(.opacity)
            } else if model.isBuffering {
                ProgressView().tint(.white).controlSize(.large)
            }

            if let text = model.subtitleText {
                Text(text)
                    .font(.system(size: landscape ? 22 : 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 2)
                    .shadow(color: .black, radius: 2)
                    .multilineTextAlignment(.center)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, 24)
                    .padding(.bottom, visible ? (landscape ? 90 : 64) : 14)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.2), value: visible)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: visible)
        .animation(.easeInOut(duration: 0.2), value: seekFlash)
        .onAppear { scheduleHide() }
        .onChange(of: model.isPlaying) { _, _ in scheduleHide() }
    }

    private func tapArea(_ delta: Double) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { seek(delta, flash: true) }
            .onTapGesture {
                visible.toggle()
                scheduleHide()
            }
    }

    private var timeline: some View {
        let length = max(model.length, 1)
        let value = min(scrub ?? model.position, length)
        return HStack(spacing: 10) {
            Text(Self.time(value))
            Slider(value: Binding(get: { value }, set: { scrub = $0 }), in: 0...length,
                   onEditingChanged: { editing in
                       if !editing, let s = scrub {
                           model.seek(s)
                           scrub = nil
                       }
                       scheduleHide()
                   })
            .tint(.white)
            Text("−" + Self.time(max(model.length - value, 0)))
        }
        .font(.caption.monospacedDigit().weight(.medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .glass(Capsule())
    }

    private func seek(_ delta: Double, flash: Bool = false) {
        model.skip(delta)
        if flash {
            seekFlash = Int(delta)
            Task {
                try? await Task.sleep(nanoseconds: 700_000_000)
                seekFlash = nil
            }
        }
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard visible, model.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, scrub == nil, model.isPlaying else { return }
            visible = false
        }
    }

    static func time(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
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
            if ep == model.episode {
                Image(systemName: "play.fill").foregroundStyle(.tint)
            } else if let p, p.watched {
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
        cfg.allowsInlineMediaPlayback = true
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
