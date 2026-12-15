import AVFoundation
import AVKit
import SwiftUI

/// The one watch screen of the app. It lives above the tabs, so a swipe down
/// shrinks it into a small window in the corner, as in YouTube, and the video
/// keeps playing while the rest of the app is browsed.
@MainActor
@Observable
final class NowPlaying {
    static let shared = NowPlaying()

    private(set) var model: PlayerModel?
    private(set) var expanded = false
    /// How far the open screen is being pulled down by a finger.
    private(set) var drag: CGFloat = 0

    func open(anime: Anime, episodes: [Episode], start: Episode) {
        if let m = model, m.anime.slug == anime.slug {
            if m.episode != start { Task { await m.load(start, resume: true) } }
        } else {
            PiPManager.shared.reset()
            model?.stop()
            model = PlayerModel(anime: anime, episodes: episodes, episode: start)
        }
        drag = 0
        withAnimation(Self.open) { expanded = true }
    }

    static let open = Animation.spring(response: 0.32, dampingFraction: 0.88)
    static let shrink = Animation.spring(response: 0.3, dampingFraction: 0.9)

    func expand() {
        guard model != nil else { return }
        withAnimation(Self.open) {
            drag = 0
            expanded = true
        }
        PiPManager.shared.updateSource()
    }

    func collapse() {
        withAnimation(Self.shrink) {
            drag = 0
            expanded = false
        }
        PiPManager.shared.updateSource()
    }

    func close() {
        PiPManager.shared.reset()
        model?.stop()
        withAnimation(.easeOut(duration: 0.2)) {
            model = nil
            expanded = false
            drag = 0
        }
    }

    /// Follows the finger exactly, with no animation of its own.
    func dragChanged(_ dy: CGFloat) {
        guard expanded else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { drag = max(0, dy) }
    }

    func dragEnded(_ dy: CGFloat, velocity: CGFloat) {
        guard expanded else { return }
        if dy > 120 || (dy > 30 && velocity > 600) {
            collapse()
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) { drag = 0 }
        }
    }
}

/// Sits over the tabs: the full watch screen, or the small window.
struct PlayerHost: View {
    private var now: NowPlaying { NowPlaying.shared }

    var body: some View {
        GeometryReader { geo in
            // 0 when open, 1 when shrunk into the corner; a finger pulling the
            // screen down moves it part of the way, so it shrinks under the finger.
            let full = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
            let p = now.expanded ? min(now.drag / max(full * 0.7, 1), 1) : 1
            ZStack(alignment: .bottomTrailing) {
                if let model = now.model {
                    // Kept in place while small, so the system player and
                    // Kodik keep running.
                    PlayerScreen(model: model)
                        .id(ObjectIdentifier(model))
                        .clipShape(RoundedRectangle(cornerRadius: 40 * p, style: .continuous))
                        .scaleEffect(1 - 0.55 * p, anchor: UnitPoint(x: 0.96, y: 0.9))
                        .offset(y: now.expanded ? now.drag * 0.3 : full * 0.15)
                        .opacity(now.expanded ? 1 - 0.25 * p : 0)
                        .allowsHitTesting(now.expanded)
                        .accessibilityHidden(!now.expanded)

                    if !now.expanded {
                        MiniPlayer(model: model)
                            .padding(.trailing, 12)
                            .padding(.bottom, 76)
                            .transition(.scale(scale: 1.6, anchor: .bottomTrailing).combined(with: .opacity))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
    }
}

/// The small window: the video itself, pause and close, a thin progress line.
struct MiniPlayer: View {
    let model: PlayerModel
    @State private var shift: CGSize = .zero

    private var isNative: Bool { model.mode == .native }

    var body: some View {
        ZStack {
            Color.black
            if isNative {
                PlayerLayerView(player: model.player, pip: .mini)
            } else {
                RemoteImage(url: model.anime.cover)
                    .overlay(Color.black.opacity(0.35))
            }
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .center)
        }
        .frame(width: 208, height: 117)
        .overlay(alignment: .top) {
            HStack {
                if isNative {
                    Button {
                        if model.isPlaying { model.player.pause() } else { model.player.play() }
                    } label: {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(model.isPlaying ? "Пауза" : "Смотреть")
                }
                Spacer()
                Button {
                    NowPlaying.shared.close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Закрыть плеер")
            }
            .foregroundStyle(.white)
            .buttonStyle(.plain)
            .padding(2)
        }
        .overlay(alignment: .bottomLeading) {
            if !isNative {
                Text(model.episode.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(8)
            }
        }
        .overlay(alignment: .bottom) {
            if isNative, model.length > 0 {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.3))
                        Rectangle().fill(Color.accentColor)
                            .frame(width: g.size.width * min(model.position / model.length, 1))
                    }
                }
                .frame(height: 3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        .offset(shift)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { NowPlaying.shared.expand() }
        // Swipe it up to open it again, or sideways off the screen to close it.
        .gesture(
            DragGesture(minimumDistance: 10)
                .onChanged { shift = $0.translation }
                .onEnded { v in
                    if v.translation.height < -60 {
                        shift = .zero
                        NowPlaying.shared.expand()
                    } else if abs(v.translation.width) > 120 || abs(v.velocity.width) > 900 {
                        NowPlaying.shared.close()
                        shift = .zero
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { shift = .zero }
                    }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(model.anime.title), \(model.episode.title)")
    }
}

/// Another view of the same video: under the system player, where picture
/// in picture starts from, and in the small window.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var pip: PiPManager.Place? = nil

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.backgroundColor = .black
        v.isUserInteractionEnabled = false
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        if let pip { PiPManager.shared.register(v.playerLayer, at: pip) }
        return v
    }

    func updateUIView(_ v: LayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }

    static func dismantleUIView(_ v: LayerView, coordinator: Coordinator) {
        MainActor.assumeIsolated { PiPManager.shared.unregister(v.playerLayer) }
    }
}

/// Picture in picture, run by the app itself so that opening the app again
/// ends it and brings the video back where it was.
@MainActor
final class PiPManager: NSObject, AVPictureInPictureControllerDelegate {
    static let shared = PiPManager()
    enum Place { case full, mini }

    private var controller: AVPictureInPictureController?
    private weak var fullLayer: AVPlayerLayer?
    private weak var miniLayer: AVPlayerLayer?
    private(set) var isActive = false
    /// Set while the app ends it because the app came back to the screen.
    private var endingOnReturn = false

    func register(_ layer: AVPlayerLayer, at place: Place) {
        switch place {
        case .full: fullLayer = layer
        case .mini: miniLayer = layer
        }
        updateSource()
    }

    func unregister(_ layer: AVPlayerLayer) {
        if fullLayer === layer { fullLayer = nil }
        if miniLayer === layer { miniLayer = nil }
        updateSource()
    }

    /// The video on screen now is where picture in picture starts from.
    func updateSource() {
        guard !isActive else { return }
        let expanded = NowPlaying.shared.expanded
        guard let layer = (expanded ? fullLayer : miniLayer) ?? fullLayer ?? miniLayer else { return }
        if let c = controller {
            if c.contentSource?.playerLayer !== layer {
                c.contentSource = AVPictureInPictureController.ContentSource(playerLayer: layer)
            }
        } else {
            guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
            let c = AVPictureInPictureController(contentSource: .init(playerLayer: layer))
            c.delegate = self
            // Leaving the app while a video plays opens picture in picture.
            c.canStartPictureInPictureAutomaticallyFromInline = true
            controller = c
        }
    }

    func start() {
        guard let c = controller else { return }
        if c.isPictureInPicturePossible {
            c.startPictureInPicture()
        } else {
            log("Картинка в картинке сейчас недоступна")
        }
    }

    /// The app is on screen again: the video goes back into it.
    func endOnReturn() {
        guard let c = controller, c.isPictureInPictureActive else { return }
        endingOnReturn = true
        c.stopPictureInPicture()
    }

    func reset() {
        controller?.stopPictureInPicture()
        controller = nil
        isActive = false
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = true
            NowPlaying.shared.model?.inPictureInPicture = true
        }
        log("Картинка в картинке: старт")
    }

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated { isActive = false }
        log("Картинка в картинке не запустилась: \(error.localizedDescription)")
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = false
            endingOnReturn = false
            NowPlaying.shared.model?.inPictureInPicture = false
            updateSource()
        }
        log("Картинка в картинке: стоп")
    }

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated {
            // The button in the floating window opens the full watch screen;
            // simply coming back to the app keeps it as it was.
            if !endingOnReturn { NowPlaying.shared.expand() }
        }
        completionHandler(true)
    }
}
