import AVFoundation
import AVKit
import SwiftUI

/// The one watch screen of the app. It lives above the tabs, so a swipe down
/// shrinks it into a small window in a corner, as in YouTube, and the video
/// keeps playing while the rest of the app is browsed.
///
/// Every frame of that move comes from one number, `progress`: 0 is the open
/// screen, 1 the small window. The video's size, place and corners, and the
/// fading of everything under it, are all worked out from it, so the move
/// never jumps and can stop and turn back at any point.
@MainActor
@Observable
final class NowPlaying {
    static let shared = NowPlaying()

    enum Corner { case topLeading, topTrailing, bottomLeading, bottomTrailing }
    enum Dismissal { case none, fade, down }

    private(set) var model: PlayerModel?
    /// Open screen or small window, as the app sees it.
    private(set) var expanded = false
    private(set) var progress: CGFloat = 0
    private(set) var corner: Corner = .bottomTrailing
    /// How far a finger has moved the small window from its corner.
    private(set) var shift: CGSize = .zero
    /// 0 to 1 while the small window goes away.
    private(set) var dismiss: CGFloat = 0
    private(set) var dismissal: Dismissal = .none
    /// The area the player lives in (the screen inside the safe area) and
    /// what lies outside it at the bottom.
    private(set) var area: CGSize = CGSize(width: 393, height: 800)
    @ObservationIgnored private(set) var bottomOutside: CGFloat = 34

    func measure(size: CGSize, bottomOutside: CGFloat) {
        self.bottomOutside = bottomOutside
        if size != area, size.width > 0, size.height > 0 { area = size }
    }

    static let miniWidth: CGFloat = 208
    static let margin: CGFloat = 12
    /// Room for the tab bar under the small window.
    static let bottomInset: CGFloat = 76
    static let topInset: CGFloat = 52

    // Springs, as Apple asks for moves that follow a finger: they pick up
    // the finger's speed and can be caught and turned back at any moment.
    static let open = Animation.spring(duration: 0.45, bounce: 0.1)
    static let shrink = Animation.spring(duration: 0.5, bounce: 0.08)
    static let snap = Animation.spring(duration: 0.45, bounce: 0.15)

    /// A spring that starts at the speed the finger let go with. Speed is
    /// given as a share of the distance left per second, as SwiftUI wants it.
    static func spring(from value: CGFloat, to target: CGFloat, speed: CGFloat, bounce: Double) -> Animation {
        let left = abs(target - value)
        guard left > 0.01, speed != 0 else { return .spring(duration: 0.5, bounce: bounce) }
        let toward = (target - value).sign == speed.sign ? abs(speed) : -abs(speed)
        let v = min(max(toward / left, -4), 8)
        return .interpolatingSpring(duration: 0.5, bounce: bounce, initialVelocity: Double(v))
    }

    var miniSize: CGSize { CGSize(width: Self.miniWidth, height: Self.miniWidth * 9 / 16) }

    func base(_ c: Corner) -> CGPoint {
        let m = miniSize
        let left = Self.margin
        let right = area.width - Self.margin - m.width
        let top = Self.topInset
        let bottom = area.height - Self.bottomInset - m.height
        switch c {
        case .topLeading: return CGPoint(x: left, y: top)
        case .topTrailing: return CGPoint(x: right, y: top)
        case .bottomLeading: return CGPoint(x: left, y: bottom)
        case .bottomTrailing: return CGPoint(x: right, y: bottom)
        }
    }

    /// Top left corner of the small window right now.
    var miniOrigin: CGPoint {
        let b = base(corner)
        return CGPoint(x: b.x + shift.width, y: b.y + shift.height)
    }

    // MARK: Opening and closing

    func open(anime: Anime, episodes: [Episode], start: Episode) {
        if let m = model, m.anime.slug == anime.slug {
            // The same episode keeps playing as it is; only another one loads.
            if m.episode.id != start.id { Task { await m.load(start, resume: true) } }
        } else {
            PiPManager.shared.reset()
            model?.stop()
            withoutAnimation {
                model = nil
                progress = 0
                shift = .zero
                dismiss = 0
                dismissal = .none
            }
            withAnimation(Self.open) {
                model = PlayerModel(anime: anime, episodes: episodes, episode: start)
                expanded = true
            }
            return
        }
        expand()
    }

    func expand() {
        guard model != nil, dismissal == .none else { return }
        withAnimation(Self.open) {
            expanded = true
            progress = 0
        }
        PiPManager.shared.updateSource()
    }

    func collapse(speed: CGFloat = 0) {
        guard model != nil else { return }
        let animation = speed == 0 ? Self.shrink : Self.spring(from: progress, to: 1, speed: speed, bounce: 0.08)
        withAnimation(animation) {
            expanded = false
            progress = 1
            shift = .zero
        }
        PiPManager.shared.updateSource()
    }

    /// The X on the small window: it fades and shrinks a little in place.
    func close() {
        finish(.fade, animation: .easeOut(duration: 0.2))
    }

    private func finish(_ kind: Dismissal, animation: Animation) {
        guard model != nil, dismissal == .none else { return }
        dismissal = kind
        model?.player.pause()
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            dismiss = 1
            if kind == .down {
                shift.height = area.height + bottomOutside + 24 - base(corner).y
            }
        } completion: {
            MainActor.assumeIsolated {
                PiPManager.shared.reset()
                self.model?.stop()
                self.withoutAnimation {
                    self.model = nil
                    self.expanded = false
                    self.progress = 0
                    self.shift = .zero
                    self.dismiss = 0
                    self.dismissal = .none
                }
            }
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    // MARK: Swipe down on the open screen

    /// Follows the finger exactly, with no animation of its own: the top of
    /// the video stays under the finger on its way to the corner.
    func dragChanged(_ dy: CGFloat) {
        guard expanded, model != nil else { return }
        if progress == 0 {
            // A swipe down always lands in a bottom corner.
            switch corner {
            case .topLeading: corner = .bottomLeading
            case .topTrailing: corner = .bottomTrailing
            default: break
            }
            shift = .zero
        }
        let travel = max(base(corner).y, 1)
        let p = min(max(dy / travel, 0), 1)
        withoutAnimation { progress = p }
    }

    func dragEnded(_ dy: CGFloat, velocity: CGFloat) {
        guard expanded, model != nil else { return }
        // The finger's speed in progress per second.
        let speed = velocity / max(base(corner).y, 1)
        // A cancelled swipe (dy 0) goes back up.
        if dy > 0, progress > 0.3 || (progress > 0.05 && velocity > 500) {
            collapse(speed: speed)
        } else {
            withAnimation(Self.spring(from: progress, to: 0, speed: speed, bounce: 0.1)) { progress = 0 }
        }
    }

    // MARK: Moving the small window

    func miniDragChanged(_ t: CGSize) {
        guard !expanded, dismissal == .none else { return }
        withoutAnimation { shift = t }
    }

    func miniDragEnded(_ t: CGSize, predicted: CGSize) {
        guard !expanded, dismissal == .none else { return }
        let m = miniSize
        let b = base(corner)
        let screenBottom = area.height + bottomOutside
        let bottomNow = b.y + t.height + m.height
        let flickDown = predicted.height - t.height > 60
        // Only pushed past the bottom edge of the screen does it close.
        if bottomNow > screenBottom + m.height * 0.3 || (bottomNow > screenBottom && flickDown) {
            withoutAnimation { shift = t }
            finish(.down, animation: .easeIn(duration: 0.2))
            return
        }
        // Anything else moves it: it settles in the corner it is thrown toward.
        let cx = b.x + predicted.width + m.width / 2
        let cy = b.y + predicted.height + m.height / 2
        let left = cx < area.width / 2
        let top = cy < area.height / 2
        let target: Corner = top ? (left ? .topLeading : .topTrailing) : (left ? .bottomLeading : .bottomTrailing)
        // The new corner and the finger's spot are set together, so the
        // window starts from exactly where it was let go.
        let from = CGPoint(x: b.x + t.width, y: b.y + t.height)
        withoutAnimation {
            corner = target
            let nb = base(target)
            shift = CGSize(width: from.x - nb.x, height: from.y - nb.y)
        }
        withAnimation(Self.snap) { shift = .zero }
    }
}

/// Sits over the tabs: the watch screen, shrunk or open, and the small
/// window's buttons on top of its video.
struct PlayerHost: View {
    private var now: NowPlaying { NowPlaying.shared }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let model = now.model {
                    // The same screen stays in place while small, so the
                    // system player and Kodik keep running.
                    PlayerScreen(model: model)
                        .id(ObjectIdentifier(model))
                        .allowsHitTesting(now.expanded)
                        .accessibilityHidden(!now.expanded)
                        .transition(.move(edge: .bottom))

                    MiniControls(model: model)
                        .modifier(PlayerGeometryReader(part: .controls))
                        .allowsHitTesting(!now.expanded && now.dismissal == .none)
                        .accessibilityHidden(now.expanded)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .onAppear { measure(geo) }
            .onChange(of: geo.size) { measure(geo) }
        }
    }

    private func measure(_ geo: GeometryProxy) {
        now.measure(size: geo.size, bottomOutside: geo.safeAreaInsets.bottom)
    }
}

/// Which part of the watch screen a geometry modifier moves.
enum PlayerPart { case video, controls, info, backdrop }

/// Reads the player's state where it is used, so a frame of the move only
/// redraws the part that moves and not the whole watch screen.
struct PlayerGeometryReader: ViewModifier {
    let part: PlayerPart

    func body(content: Content) -> some View {
        let now = NowPlaying.shared
        let origin = now.miniOrigin
        content.modifier(PlayerGeometry(
            part: part,
            progress: now.progress,
            miniX: origin.x,
            miniY: origin.y,
            dismiss: now.dismiss,
            fades: now.dismissal == .fade,
            width: now.area.width,
            miniWidth: NowPlaying.miniWidth
        ))
    }
}

/// Places a part of the watch screen for any point of the move. SwiftUI
/// animates the numbers themselves, so every frame in between is worked out
/// here and nothing switches at the end.
struct PlayerGeometry: ViewModifier, Animatable {
    let part: PlayerPart
    var progress: CGFloat
    var miniX: CGFloat
    var miniY: CGFloat
    var dismiss: CGFloat
    let fades: Bool
    let width: CGFloat
    let miniWidth: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(progress, dismiss), AnimatablePair(miniX, miniY)) }
        set {
            progress = newValue.first.first
            dismiss = newValue.first.second
            miniX = newValue.second.first
            miniY = newValue.second.second
        }
    }

    private static func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }

    func body(content: Content) -> some View {
        let p = Self.clamp(progress)
        let d = Self.clamp(dismiss)
        // The X makes the window shrink a little around its middle.
        let k = fades ? 1 - 0.12 * d : 1
        let miniH = miniWidth * 9 / 16
        let inset = CGSize(width: miniWidth * (1 - k) / 2, height: miniH * (1 - k) / 2)
        switch part {
        case .video:
            let s = (1 + (miniWidth / max(width, 1) - 1) * p) * (1 + (k - 1) * p)
            let radius = 12 * p
            content
                .clipShape(RoundedRectangle(cornerRadius: radius / max(s, 0.01), style: .continuous))
                .scaleEffect(s, anchor: .topLeading)
                .offset(x: (miniX + inset.width) * p, y: (miniY + inset.height) * p)
                .opacity(1 - d)
        case .controls:
            // Lies exactly over the video at every point of the move, so the
            // shrinking video turns into the small window bit by bit: the
            // shade and the buttons fade in as it goes, not at the end.
            let s = (1 + (miniWidth / max(width, 1) - 1) * p) * (1 + (k - 1) * p)
            let w = width * s
            content
                .frame(width: w, height: w * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: 12 * p, style: .continuous))
                .offset(x: (miniX + inset.width) * p, y: (miniY + inset.height) * p)
                .opacity(Self.clamp((p - 0.1) / 0.6) * (1 - d))
        case .info:
            content
                .opacity(Self.clamp(1 - 2.5 * p))
                .offset(y: 60 * p)
        case .backdrop:
            content
                .opacity(Self.clamp(1 - 1.6 * p))
        }
    }
}

/// The small window's own buttons, over the shrunk video: pause, close, a
/// thin progress line. A tap opens the player, a drag moves the window.
struct MiniControls: View {
    let model: PlayerModel

    private var isNative: Bool { model.mode == .native }
    private var now: NowPlaying { NowPlaying.shared }

    var body: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .center)
            if !isNative {
                Text(model.episode.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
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
                    now.close()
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
        .contentShape(Rectangle())
        // Only a single tap opens it; a drag only moves it.
        .onTapGesture { now.expand() }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { now.miniDragChanged($0.translation) }
                .onEnded { now.miniDragEnded($0.translation, predicted: $0.predictedEndTranslation) }
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(model.anime.title), \(model.episode.title)")
        .accessibilityAction(named: "Открыть") { now.expand() }
    }
}

/// Another view of the same video, under the system player: picture in
/// picture starts from it.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var pip = false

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
        if pip { PiPManager.shared.register(v.playerLayer) }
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
    private var controller: AVPictureInPictureController?
    private weak var layer: AVPlayerLayer?
    private(set) var isActive = false
    /// Set while the app ends it because the app came back to the screen.
    private var endingOnReturn = false

    func register(_ layer: AVPlayerLayer) {
        self.layer = layer
        updateSource()
    }

    func unregister(_ layer: AVPlayerLayer) {
        if self.layer === layer { self.layer = nil }
        updateSource()
    }

    /// The video on screen, open or shrunk, is where picture in picture
    /// starts from.
    func updateSource() {
        guard !isActive, let layer else { return }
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
