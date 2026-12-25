import AVFoundation
import AVKit
import SwiftUI

/// The one watch screen of the app. It lies over the tabs, so a swipe down
/// shrinks it into a small window in a corner, as in YouTube, and the video
/// keeps playing while the rest of the app is browsed.
///
/// Every frame of that move comes from one number, `progress`: 0 is the open
/// screen, 1 the small window. The video's size, place and corners, the
/// small window's shade and buttons, and the fading of everything under the
/// video are all worked out from it, so the move never jumps and can stop
/// and turn back at any point.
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
    /// The screen and its safe area, in the window's points.
    private(set) var screen = CGSize(width: 393, height: 852)
    private(set) var safeTop: CGFloat = 59
    @ObservationIgnored private(set) var safeBottom: CGFloat = 34
    /// Where the watch screen is and whether it is up: for the log only.
    @ObservationIgnored var shownTop: CGFloat?
    @ObservationIgnored var screenUp = false

    /// A player kept ready: made on the title page for «Продолжить», or the
    /// one just closed. Opening the same episode again reuses it at once.
    @ObservationIgnored private var spare: (model: PlayerModel, at: Date)?

    /// Ends a closing whose animation never reported its end.
    @ObservationIgnored private var closingGuard: Task<Void, Never>?

    /// iPad: the video fills the screen (an iPhone turns sideways instead).
    var padFullScreen = false
    /// iPad: the column beside the video (episodes, seasons, comments); 0 without it.
    var railWidth: CGFloat = 0

    static let miniWidth: CGFloat = 208
    static let margin: CGFloat = 12

    // Springs, as Apple asks for moves that follow a finger: they pick up
    // the finger's speed and can be caught and turned back at any moment.
    // No bounce on the big move: the card's size is held between open and
    // small, so an overshoot past either end would stop dead for a few
    // frames and read as a jerk at the start or the end.
    static let open = Animation.spring(duration: 0.42, bounce: 0).speed(slowMotion)
    static let shrink = Animation.spring(duration: 0.45, bounce: 0).speed(slowMotion)
    /// UI tests only: ten times slower, so a frame in the middle can be checked.
    static let slowMotion: Double = ProcessInfo.processInfo.arguments.contains("-UITestSlowMotion") ? 0.1 : 1
    static let snap = Animation.spring(duration: 0.45, bounce: 0.15)

    /// A spring that starts at the speed the finger let go with. Speed is
    /// given as a share of the distance left per second, as SwiftUI wants it.
    static func spring(from value: CGFloat, to target: CGFloat, speed: CGFloat, bounce: Double,
                       duration: Double = 0.5) -> Animation {
        let gap: CGFloat = target - value
        let left: CGFloat = abs(gap)
        guard left > 0.01, speed != 0 else { return .spring(duration: duration, bounce: bounce) }
        let sameWay: Bool = gap.sign == speed.sign
        let toward: CGFloat = sameWay ? abs(speed) : -abs(speed)
        let ratio: CGFloat = toward / left
        let v: CGFloat = min(max(ratio, -4), 8)
        return .interpolatingSpring(duration: duration, bounce: bounce, initialVelocity: Double(v))
    }

    var miniSize: CGSize { CGSize(width: Self.miniWidth, height: Self.miniWidth * 9 / 16) }

    /// Where the video lies on the open screen, in the window's points.
    var videoRest: CGRect {
        let w: CGFloat = max(screen.width - railWidth, 1)
        return CGRect(x: 0, y: safeTop, width: w, height: w * 9 / 16)
    }

    func base(_ c: Corner) -> CGPoint {
        let m: CGSize = miniSize
        let left: CGFloat = Self.margin
        let right: CGFloat = screen.width - Self.margin - m.width
        let top: CGFloat = safeTop + 52
        // It rests just above the app's tab bar, never under it; while
        // episodes are picked, above the picking bar that takes its place.
        let sel = EpisodeSelection.shared
        let barHeight: CGFloat = sel.active ? max(sel.barHeight, AppTabBar.height) : AppTabBar.height
        let barTop: CGFloat = screen.height - AppTabBar.bottomGap(safeBottom) - barHeight
        let bottom: CGFloat = barTop - 10 - m.height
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

    var miniFrame: CGRect { CGRect(origin: miniOrigin, size: miniSize) }

    func measure(screen size: CGSize, top: CGFloat, bottom: CGFloat) {
        guard size.width > 0, size.height > 0 else { return }
        if size != screen { screen = size }
        if top != safeTop { safeTop = top }
        safeBottom = bottom
    }

    // MARK: Opening and closing

    /// A tap whose episodes are still asked from the site. Another screen or
    /// another episode opened meanwhile, and it no longer counts: the player
    /// once came up by itself, long after the tap.
    struct Ask: Equatable {
        let slug: String
        let id = UUID()
    }
    private(set) var ask: Ask?

    func beginAsk(_ slug: String) -> Ask {
        let new = Ask(slug: slug)
        ask = new
        return new
    }

    func endAsk(_ a: Ask) {
        if ask == a { ask = nil }
    }

    /// The episode is on the phone: it starts now, and the site's episode
    /// list and spot come while it plays.
    /// `continues`: by «Продолжить», which goes where the title stands.
    func openFromPhone(anime: Anime, episodes: [Episode], start: Episode, continues: Bool = false) {
        open(anime: anime, episodes: episodes, start: start, fromPhone: true, continues: continues)
    }

    /// Another tab or page came on screen.
    func movedAway() {
        guard ask != nil else { return }
        log("Плеер: нажатие отменено, открыт другой экран")
        ask = nil
    }

    func open(anime: Anime, episodes: [Episode], start: Episode, fromPhone: Bool = false, continues: Bool = false) {
        ask = nil
        trace("открытие: \(anime.slug), серия id \(start.id)")
        log("Плеер: открываю \(start.label) (\(model == nil ? "плеера не было" : "плеер уже был"))")
        // A closing that hasn't finished is finished now, so the tap always works.
        if dismissal != .none, let m = model { completeDismiss(m) }
        if let m = model, m.anime.slug == anime.slug {
            // The same episode keeps playing as it is; only another one loads.
            if m.episode.id != start.id { Task { await m.load(start, resume: true) } }
            expand()
            return
        }
        PiPManager.shared.reset()
        if let old = model { keep(old) }
        withoutAnimation {
            model = nil
            DownloadManager.shared.removeWatched()
            progress = 0
            shift = .zero
            dismiss = 0
            dismissal = .none
        }
        let m: PlayerModel
        if let s = takeSpare(slug: anime.slug, episode: start) {
            trace("открытие: беру готовый заранее плеер")
            m = s
            m.activate()
        } else {
            trace("открытие: новый плеер")
            m = PlayerModel(anime: anime, episodes: episodes, episode: start)
            m.listFromPhone = fromPhone
            m.continuesTitle = continues
        }
        FrameRate.shared.boost()
        withAnimation(Self.open) {
            model = m
            expanded = true
        }
        checkShown(m)
    }

    /// The watch screen once didn't come up while the video played: a
    /// second after opening, the log says where the screen is if it isn't
    /// in place. Nothing is changed, it is only written down.
    private func checkShown(_ m: PlayerModel) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, self.model === m, self.expanded, self.dismissal == .none else { return }
            let top = self.shownTop
            if self.screenUp, let top, abs(top) < self.screen.height * 0.25 { return }
            log("Плеер НЕ на экране: экран \(self.screenUp ? "есть" : "нет"), верх \(top.map { String(Int($0)) } ?? "?"), progress \(String(format: "%.2f", self.progress)), запущен \(m.isStarted)")
        }
    }

    /// The title page gets the episode behind «Продолжить» ready while it
    /// is on screen: the video is opened and moved to the spot, paused.
    func prepare(anime: Anime, episodes: [Episode], episode: Episode) {
        guard model == nil else { return }
        if let s = spare, s.model.anime.slug == anime.slug, s.model.episode.id == episode.id,
           Date().timeIntervalSince(s.at) < 600 {
            return
        }
        dropSpare()
        trace("подготовка: \(anime.slug), серия id \(episode.id)")
        let m = PlayerModel(anime: anime, episodes: episodes, episode: episode)
        spare = (m, Date())
        Task { await m.start(autoplay: false) }
    }

    /// The title page went away: a player made ready for it is not needed.
    func titleClosed(slug: String) {
        guard let s = spare, s.model.anime.slug == slug, s.model.isPrepared else { return }
        dropSpare()
    }

    private func keep(_ m: PlayerModel) {
        trace("сохраняю закрытую серию")
        dropSpare()
        m.park()
        spare = (m, Date())
    }

    private func takeSpare(slug: String, episode: Episode) -> PlayerModel? {
        guard let s = spare else { return nil }
        spare = nil
        if s.model.anime.slug == slug, s.model.episode.id == episode.id,
           Date().timeIntervalSince(s.at) < 900 {
            return s.model
        }
        s.model.stop()
        return nil
    }

    /// Other devices moved these titles on (each with the episode it stood on
    /// here): a player kept ready at the old spot is let go, and after a
    /// return to the app a paused one moves along.
    func spotsChanged(_ before: [String: Int?], returning: Bool) {
        if let s = spare, before[s.model.anime.slug] != nil { dropSpare() }
        guard returning, let m = model, dismissal == .none, let was = before[m.anime.slug] else { return }
        Task { await m.followOtherDevice(from: was) }
    }

    private func dropSpare() {
        spare?.model.stop()
        spare = nil
    }

    func expand() {
        guard model != nil, dismissal == .none else { return }
        trace("разворачиваю плеер")
        dragOrigin = nil
        FrameRate.shared.boost()
        withAnimation(Self.open, completionCriteria: .removed) {
            expanded = true
            progress = 0
        } completion: {
            Self.updateSource()
        }
    }

    func collapse(speed: CGFloat = 0) {
        guard model != nil else { return }
        trace("сворачиваю плеер")
        FrameRate.shared.boost()
        let animation: Animation = speed == 0
            ? Self.shrink
            : Self.spring(from: progress, to: 1, speed: speed, bounce: 0, duration: 0.45).speed(Self.slowMotion)
        withAnimation(animation, completionCriteria: .removed) {
            expanded = false
            padFullScreen = false
            progress = 1
            shift = .zero
        } completion: {
            Self.updateSource()
        }
    }

    /// Picture in picture is set up once the move has fully ended, not during
    /// its frames, where making its controller cost a visible hitch.
    private nonisolated static func updateSource() {
        MainActor.assumeIsolated { PiPManager.shared.updateSource() }
    }

    /// The X on the small window: it fades and shrinks a little in place.
    func close() {
        finish(.fade, animation: .easeOut(duration: 0.22))
    }

    private func finish(_ kind: Dismissal, animation: Animation) {
        guard let m = model, dismissal == .none else { return }
        dismissal = kind
        FrameRate.shared.boost()
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            dismiss = 1
            if kind == .down {
                let below: CGFloat = screen.height + 24
                shift.height = below - base(corner).y
            }
        } completion: {
            MainActor.assumeIsolated { self.completeDismiss(m) }
        }
        // In case SwiftUI never reports the end of the move; the log says so.
        closingGuard = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard let self, !Task.isCancelled, self.dismissal != .none, self.model === m else { return }
            log("Закрытие плеера: конец анимации не пришёл, закрываю по страховке")
            self.completeDismiss(m)
        }
    }

    /// Ends a closing once: the player is kept paused for a while, so opening
    /// the same episode again starts at once.
    private func completeDismiss(_ m: PlayerModel) {
        guard dismissal != .none, model === m else { return }
        closingGuard?.cancel()
        closingGuard = nil
        trace("закрытие: убираю плеер")
        PiPManager.shared.reset()
        keep(m)
        withoutAnimation {
            model = nil
            DownloadManager.shared.removeWatched()
            expanded = false
            progress = 0
            shift = .zero
            dismiss = 0
            dismissal = .none
        }
        SystemNowPlaying.shared.refresh()
    }

    /// Made ready the moment the app opens: the episode «Продолжить» would
    /// play for the title watched last, so its page starts it at once.
    func prepareLastWatched() async {
        guard model == nil, spare == nil, let entry = Store.shared.history.first else { return }
        let anime = entry.anime
        trace("подготовка при запуске: \(anime.slug)")
        async let list = API.shared.episodes(anime.slug)
        async let site: SiteBookmark? = SiteSync.shared.refresh(anime.slug)
        _ = await site
        guard let episodes = try? await list, !episodes.isEmpty else { return }
        guard model == nil, spare == nil else { return }
        let episode = SiteSync.shared.resumePoint(slug: anime.slug, episodes: episodes)?.episode ?? episodes[0]
        log("Заранее готовлю «Продолжить»: \(anime.title), \(episode.label)")
        prepare(anime: anime, episodes: episodes, episode: episode)
    }

    private func withoutAnimation(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    // MARK: Swipe down on the open screen

    private var travel: CGFloat { max(base(corner).y - videoRest.minY, 1) }

    /// Where the finger was when the swipe was recognised. A gesture only
    /// starts after the finger has moved a little, and without this the
    /// video would jump by that much on its first frame.
    @ObservationIgnored private var dragOrigin: CGFloat?

    /// Follows the finger exactly, with no animation of its own: the top of
    /// the video stays under the finger on its way to the corner.
    func dragChanged(_ dy: CGFloat) {
        guard expanded, model != nil else { return }
        if dragOrigin == nil { dragOrigin = dy }
        let moved: CGFloat = dy - (dragOrigin ?? dy)
        if progress == 0 {
            // A swipe down always lands in a bottom corner.
            switch corner {
            case .topLeading: corner = .bottomLeading
            case .topTrailing: corner = .bottomTrailing
            default: break
            }
            shift = .zero
        }
        let raw: CGFloat = moved / travel
        let p: CGFloat = min(max(raw, 0), 1)
        FrameRate.shared.boost()
        withoutAnimation { progress = p }
    }

    func dragEnded(_ dy: CGFloat, velocity: CGFloat) {
        let origin: CGFloat = dragOrigin ?? 0
        dragOrigin = nil
        guard expanded, model != nil else { return }
        FrameRate.shared.boost()
        // The finger's speed in progress per second.
        let speed: CGFloat = velocity / travel
        let farEnough: Bool = progress > 0.3
        let flicked: Bool = progress > 0.05 && velocity > 500
        // A cancelled swipe (dy 0) goes back up.
        if dy - origin > 0, farEnough || flicked {
            collapse(speed: speed)
        } else {
            withAnimation(Self.spring(from: progress, to: 0, speed: speed, bounce: 0, duration: 0.42)) { progress = 0 }
        }
    }

    // MARK: Moving the small window

    func miniDragChanged(_ t: CGSize) {
        guard !expanded, dismissal == .none else { return }
        FrameRate.shared.boost()
        withoutAnimation { shift = t }
    }

    func miniDragEnded(_ t: CGSize, predicted: CGSize, velocity: CGSize) {
        guard !expanded, dismissal == .none else { return }
        FrameRate.shared.boost()
        let m: CGSize = miniSize
        let b: CGPoint = base(corner)
        let topNow: CGFloat = b.y + t.height
        let bottomNow: CGFloat = topNow + m.height
        let flickDown: Bool = velocity.height > 300
        let farPast: Bool = bottomNow > screen.height + m.height * 0.3
        let pastWithFlick: Bool = bottomNow > screen.height && flickDown
        // Only pushed past the bottom edge of the screen does it close. It
        // keeps going down at the finger's speed while it fades.
        if farPast || pastWithFlick {
            withoutAnimation { shift = t }
            let left: CGFloat = max(screen.height + 24 - topNow, 1)
            let speed: CGFloat = max(velocity.height, 0) / left
            let start: Double = Double(min(speed, 8))
            let animation: Animation = speed > 0
                ? .interpolatingSpring(duration: 0.32, bounce: 0, initialVelocity: start)
                : .easeOut(duration: 0.25)
            finish(.down, animation: animation)
            return
        }
        // Anything else moves it: it settles in the corner it is thrown toward.
        let cx: CGFloat = b.x + predicted.width + m.width / 2
        let cy: CGFloat = b.y + predicted.height + m.height / 2
        let left: Bool = cx < screen.width / 2
        let top: Bool = cy < screen.height / 2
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

/// The watch screen, open or shrunk, over the tabs and under the tab bar.
struct PlayerHost: View {
    /// The open player, from the root view: a new one always redraws this.
    let current: ObjectIdentifier?
    private var now: NowPlaying { NowPlaying.shared }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .allowsHitTesting(false)
            if let model = now.model {
                // The same screen stays in place while small, so the system
                // player and Kodik keep running.
                PlayerScreen(model: model)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
                        NowPlaying.shared.shownTop = y
                    }
                    .id(ObjectIdentifier(model))
                    .accessibilityHidden(!now.expanded)
                    .transition(.move(edge: .bottom))
            }
        }
        .onAppear { PlayerWindow.measure() }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
            // After the layout pass, never during it.
            DispatchQueue.main.async { PlayerWindow.measure() }
        }
    }
}

/// Which part of the watch screen a geometry modifier moves.
enum PlayerPart { case info, backdrop, line }

/// Reads the player's state where it is used, so a frame of the move only
/// redraws the part that moves and not the whole watch screen.
struct PlayerGeometryReader: ViewModifier {
    let part: PlayerPart

    func body(content: Content) -> some View {
        content.modifier(PlayerFade(part: part, progress: NowPlaying.shared.progress))
    }
}

/// Everything under the video fades away and sinks a little as it shrinks.
struct PlayerFade: ViewModifier, Animatable {
    let part: PlayerPart
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let p: CGFloat = min(max(progress, 0), 1)
        let infoOpacity: CGFloat = min(max(1 - 2.5 * p, 0), 1)
        let backdropOpacity: CGFloat = min(max(1 - 1.6 * p, 0), 1)
        let sink: CGFloat = 60 * p
        switch part {
        case .info:
            content
                .opacity(infoOpacity)
                .offset(y: sink)
                .allowsHitTesting(p < 0.01)
        case .line:
            // Rides on the video's edge and gives way to the small window's own line.
            content
                .opacity(1 - min(max((p - 0.1) / 0.6, 0), 1))
                .allowsHitTesting(p < 0.01)
        case .backdrop:
            content
                .opacity(backdropOpacity)
                // Open: it takes the touches, so nothing under the player is pressed.
                .allowsHitTesting(p < 0.01)
        }
    }
}

/// Reads the player's state for the video card.
struct PlayerCardReader: ViewModifier {
    let model: PlayerModel

    func body(content: Content) -> some View {
        let now = NowPlaying.shared
        let origin: CGPoint = now.miniOrigin
        let rest: CGRect = now.videoRest
        let fades: Bool = now.dismissal == .fade
        let interactive: Bool = !now.expanded && now.dismissal == .none
        let miniX: CGFloat = origin.x - rest.minX
        let miniY: CGFloat = origin.y - rest.minY
        content.modifier(PlayerCard(
            model: model,
            progress: now.progress,
            miniX: miniX,
            miniY: miniY,
            dismiss: now.dismiss,
            fades: fades,
            interactive: interactive,
            width: rest.width,
            miniWidth: NowPlaying.miniWidth
        ))
    }
}

/// The video and the small window are one card: the video shrinks into the
/// corner, and the small window's shade and buttons lie over it the whole
/// way, fading in as it goes. SwiftUI animates the numbers themselves, so
/// every frame in between is worked out here and nothing switches at the end.
struct PlayerCard: ViewModifier, Animatable {
    let model: PlayerModel
    var progress: CGFloat
    /// The small window's top left corner, measured from where the video rests.
    var miniX: CGFloat
    var miniY: CGFloat
    var dismiss: CGFloat
    let fades: Bool
    let interactive: Bool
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

    @ViewBuilder
    func body(content: Content) -> some View {
        let p: CGFloat = Self.clamp(progress)
        let d: CGFloat = Self.clamp(dismiss)
        // The X makes the window shrink a little around its middle.
        let k: CGFloat = fades ? 1 - 0.12 * d : 1
        let miniH: CGFloat = miniWidth * 9 / 16
        let shrink: CGFloat = 1 - k
        let inset = CGSize(width: miniWidth * shrink / 2, height: miniH * shrink / 2)
        let ratio: CGFloat = miniWidth / max(width, 1)
        let toMini: CGFloat = 1 + (ratio - 1) * p
        let toClose: CGFloat = 1 - shrink * p
        let s: CGFloat = max(toMini * toClose, 0.05)
        let radius: CGFloat = 12 * p
        let controlsOpacity: CGFloat = Self.clamp((p - 0.1) / 0.6)
        let dx: CGFloat = (miniX + inset.width) * p
        let dy: CGFloat = (miniY + inset.height) * p
        content
            // The video's own controls only on the open screen; the small
            // window's buttons take the touches once it shrinks.
            .allowsHitTesting(!interactive)
            .overlay(alignment: .topLeading) {
                // Blown up to the video's size, so once the card has shrunk
                // the buttons are their normal size.
                // Laid out once at the small window's size and only scaled
                // after that, so no frame of the move lays anything out.
                MiniControls(model: model)
                    .frame(width: miniWidth, height: miniH)
                    .scaleEffect(width / miniWidth, anchor: .topLeading)
                    .opacity(controlsOpacity)
                    .allowsHitTesting(interactive)
            }
            .clipShape(PlayerCardClip(active: p > 0.001, radius: radius / s))
            .scaleEffect(s, anchor: .topLeading)
            .offset(x: dx, y: dy)
            .opacity(1 - d)
    }
}

/// Leaves the expanded scrubber knob unclipped across the bottom video edge,
/// and clips cleanly to rounded corners while shrinking into the mini player.
private struct PlayerCardClip: Shape {
    var active: Bool
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        if active {
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        }
        return Path(rect.insetBy(dx: -24, dy: -24))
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
                        model.togglePlay()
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
                .onEnded {
                    now.miniDragEnded($0.translation, predicted: $0.predictedEndTranslation,
                                      velocity: $0.velocity)
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(model.anime.title), \(model.episode.title)")
        .accessibilityAction(named: "Открыть") { now.expand() }
        .accessibilityIdentifier("player.mini")
    }
}

// MARK: - Screen size

enum PlayerWindow {
    static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }

    /// The screen and safe area from the window itself, so the small
    /// window's place doesn't depend on how SwiftUI laid out the player.
    @MainActor
    static func measure() {
        guard let w = keyWindow() else { return }
        NowPlaying.shared.measure(screen: w.bounds.size, top: w.safeAreaInsets.top, bottom: w.safeAreaInsets.bottom)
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
    /// For the log: when picture in picture can start and when it can't.
    private var possible: NSKeyValueObservation?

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
        guard !isActive else { return }
        // Turned off in Settings: no picture in picture at all, also not on leaving the app.
        guard Prefs.pip else {
            controller = nil
            return
        }
        guard let layer else { return }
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
            possible = c.observe(\.isPictureInPicturePossible, options: [.new]) { c, _ in
                let can = c.isPictureInPicturePossible
                log("Картинка в картинке: \(can ? "можно" : "нельзя") запустить")
            }
            controller = c
        }
    }

    func start() {
        guard Prefs.pip, let c = controller else { return }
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
        if controller?.isPictureInPictureActive == true { log("Картинка в картинке: закрываю, плеер открывает другой тайтл или закрывается") }
        controller?.stopPictureInPicture()
        possible = nil
        controller = nil
        isActive = false
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = true
            NowPlaying.shared.model?.inPictureInPicture = true
            SystemNowPlaying.shared.refresh()
        }
        log("Картинка в картинке: старт")
    }

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated { isActive = false }
        log("Картинка в картинке не запустилась: \(error.localizedDescription)")
    }

    nonisolated func pictureInPictureControllerWillStopPictureInPicture(_ c: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            let p = NowPlaying.shared.model?.player
            let item = p?.currentItem.map { "\($0.status.rawValue)" } ?? "нет"
            log("Картинка в картинке закрывается: \(endingOnReturn ? "возврат в приложение" : "закрыта в окне или системой"), видео \(item), rate \(p?.rate ?? 0)")
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = false
            endingOnReturn = false
            NowPlaying.shared.model?.inPictureInPicture = false
            updateSource()
            SystemNowPlaying.shared.refresh()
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
