import AVKit
import SwiftUI
import WebKit

struct PlayerScreen: View {
    @State private var model: PlayerModel
    @State private var showLogin = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var vSize

    init(anime: Anime, episodes: [Episode], start: Episode) {
        _model = State(initialValue: PlayerModel(anime: anime, episodes: episodes, episode: start))
    }

    private var auth: Auth { Auth.shared }

    var body: some View {
        VStack(spacing: 0) {
            if vSize != .compact { topBar }
            video
            if vSize != .compact {
                ScrollViewReader { proxy in
                    ScrollView {
                        controls(proxy)
                    }
                }
            }
        }
        .background(vSize == .compact ? Color.black : Color(uiColor: .systemBackground))
        .statusBarHidden(vSize == .compact)
        .task { await model.start() }
        .onAppear { model.screenAppeared() }
        .onDisappear { model.screenDisappeared() }
        .sheet(isPresented: $showLogin, onDismiss: {
            if auth.isLoggedIn { Task { await model.load(model.episode, resume: true) } }
        }) {
            LoginView()
        }
    }

    // MARK: Parts

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 36, height: 36)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.anime.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(model.episode.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var video: some View {
        ZStack {
            Color.black
            switch model.mode {
            case .loading:
                ProgressView().tint(.white)
            case .native:
                PlayerControllerView(model: model, subtitle: model.subtitleText)
            case .kodik(let url):
                KodikView(url: url)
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
            if model.inOpening && !Prefs.skipOpening {
                Button {
                    model.skipOpening()
                } label: {
                    Label("Пропустить опенинг", systemImage: "forward.fill")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .padding(.trailing, 12)
                .padding(.bottom, 56)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .overlay(alignment: .topLeading) {
            if vSize == .compact {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .padding(12)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.inOpening)
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: vSize == .compact ? .infinity : nil)
        .ignoresSafeArea(edges: vSize == .compact ? .all : [])
    }

    @ViewBuilder
    private func controls(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 8) {
                Button {
                    Task { await model.goPrevious() }
                } label: {
                    Label("Назад", systemImage: "backward.end.fill").padding(.horizontal, 10)
                }
                .buttonStyle(ActionButtonStyle())
                .disabled(model.previous == nil)

                Button {
                    Task { await model.goNext() }
                } label: {
                    Label("Следующая", systemImage: "forward.end.fill").padding(.horizontal, 10)
                }
                .buttonStyle(ActionButtonStyle())
                .disabled(model.next == nil)

                Spacer()

                if model.current?.subtitles.isEmpty == false && model.mode == .native {
                    Button {
                        model.subtitlesOn.toggle()
                    } label: {
                        Image(systemName: model.subtitlesOn ? "captions.bubble.fill" : "captions.bubble")
                    }
                    .buttonStyle(ActionButtonStyle(selected: model.subtitlesOn))
                }
            }
            .labelStyle(.titleAndIcon)
            .font(.subheadline)

            if !auth.isLoggedIn {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.title3)
                        .foregroundStyle(.tint)
                    Text("Плеер AnimeLib открывается после входа. Без входа доступен только Kodik.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Войти") { showLogin = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let t = model.current, t.isNative, t.qualities.count > 1 {
                section("Качество") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(t.qualities, id: \.quality) { q in
                                Button("\(q.quality)p") {
                                    Task { await model.setQuality(q.quality) }
                                }
                                .buttonStyle(ChipButtonStyle(selected: model.quality == q.quality))
                            }
                        }
                    }
                }
            }

            if !model.nativeTranslations.isEmpty {
                section("Плеер AnimeLib") { translationList(model.nativeTranslations) }
            }
            if !model.kodikTranslations.isEmpty {
                section("Kodik") { translationList(model.kodikTranslations) }
            }

            if model.episodes.count > 1 {
                section("Серии") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(model.episodes) { ep in
                                Button(ep.number) {
                                    Task { await model.load(ep, resume: true) }
                                }
                                .buttonStyle(ChipButtonStyle(selected: ep == model.episode,
                                                             dimmed: Store.shared.progress[ep.id]?.watched == true))
                                .id(ep.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onAppear { proxy.scrollTo(model.episode.id, anchor: .center) }
                    .onChange(of: model.episode) { _, ep in
                        withAnimation { proxy.scrollTo(ep.id, anchor: .center) }
                    }
                }
            }
        }
        .padding(16)
        .animation(.default, value: model.translations)
    }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            content()
        }
    }

    private func translationList(_ list: [Translation]) -> some View {
        VStack(spacing: 0) {
            ForEach(list) { t in
                Button {
                    Task { await model.select(t) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(t.team)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.primary)
                                if TranslationPicker.isFavorite(t) {
                                    Image(systemName: "star.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.yellow)
                                }
                            }
                            Text(t.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if t == model.current {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.tint)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if t != list.last { Divider().padding(.leading, 12) }
            }
        }
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(.snappy, value: model.current)
    }
}

/// System player (PiP, AirPlay, fullscreen) with our subtitles on top of the picture.
struct PlayerControllerView: UIViewControllerRepresentable {
    let model: PlayerModel
    let subtitle: String?

    @MainActor
    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        var label: UILabel?
        let model: PlayerModel

        init(model: PlayerModel) { self.model = model }

        func playerViewController(_ vc: AVPlayerViewController,
                                  willBeginFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
            model.inSystemFullScreen = true
        }

        func playerViewController(_ vc: AVPlayerViewController,
                                  willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
            let wasPlaying = vc.player?.rate ?? 0 > 0
            coordinator.animate(alongsideTransition: nil) { [model] _ in
                model.inSystemFullScreen = false
                // Keep playing in the small player after leaving full screen.
                if wasPlaying { vc.player?.play() }
            }
        }

        func playerViewControllerWillStartPictureInPicture(_ vc: AVPlayerViewController) {
            model.inPictureInPicture = true
            PictureInPictureKeeper.shared.controller = vc
            log("Картинка в картинке: старт")
        }

        func playerViewController(_ vc: AVPlayerViewController, failedToStartPictureInPictureWithError error: Error) {
            model.inPictureInPicture = false
            PictureInPictureKeeper.shared.controller = nil
            log("Картинка в картинке не запустилась: \(error.localizedDescription)")
        }

        func playerViewControllerDidStopPictureInPicture(_ vc: AVPlayerViewController) {
            model.pictureInPictureStopped()
            PictureInPictureKeeper.shared.controller = nil
            log("Картинка в картинке: стоп")
        }

        func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(_ vc: AVPlayerViewController) -> Bool {
            false
        }

        func playerViewController(_ vc: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
            completionHandler(!model.isScreenClosed)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = model.player
        vc.delegate = context.coordinator
        vc.allowsPictureInPicturePlayback = true
        vc.updatesNowPlayingInfoCenter = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.videoGravity = .resizeAspect
        vc.loadViewIfNeeded()

        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isUserInteractionEnabled = false
        if let overlay = vc.contentOverlayView {
            overlay.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                label.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -18),
                label.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -16),
            ])
        }
        context.coordinator.label = label
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== model.player { vc.player = model.player }
        guard let label = context.coordinator.label else { return }
        guard let subtitle else {
            label.attributedText = nil
            return
        }
        let size: CGFloat = vc.view.bounds.width > 600 ? 22 : 16
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = .zero
        label.attributedText = NSAttributedString(string: subtitle, attributes: [
            .font: UIFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: UIColor.white,
            .strokeColor: UIColor.black,
            .strokeWidth: -2.5,
            .shadow: shadow,
        ])
    }
}

/// Kodik's own web player, loaded the way the site embeds it.
struct KodikView: UIViewRepresentable {
    let url: URL

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loaded: URL?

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
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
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

    private func load(_ web: WKWebView, _ context: Context) {
        context.coordinator.loaded = url
        var req = URLRequest(url: url)
        req.setValue(Prefs.site + "/", forHTTPHeaderField: "Referer")
        web.load(req)
    }
}

/// Holds the player controller while picture in picture runs, so closing the
/// player screen doesn't stop the floating video.
@MainActor
final class PictureInPictureKeeper {
    static let shared = PictureInPictureKeeper()
    var controller: AVPlayerViewController?
}
