import AVKit
import Combine
import SwiftUI

/// Turns the screen for the player's full screen button.
@MainActor
enum ScreenTurn {
    /// The screen is turning, or the video growing or shrinking on an iPad.
    /// The buttons neither come nor go meanwhile: the line under the video
    /// jumped when they left halfway through (2.57.13).
    /// Told by a message, not watched by the views: drawn anew as a turn
    /// ends, the line stopped a few points short of its place.
    @MainActor private(set) static var turning = false
    /// The turn is over.
    static let over = PassthroughSubject<Void, Never>()
    /// A turn asked for that has not come yet.
    @MainActor private static var asked: Bool?
    /// Turns on their way.
    @MainActor private static var running = 0

    @MainActor private static var sideways: Bool { scene?.effectiveGeometry.interfaceOrientation.isLandscape ?? false }

    @MainActor static func began() {
        running += 1
        turning = true
    }

    @MainActor static func ended() {
        running -= 1
        guard running == 0 else { return }
        // Asked to go back halfway: that turn comes next.
        if let to = asked, to != sideways { return }
        asked = nil
        finish()
    }

    @MainActor private static func finish() {
        guard turning else { return }
        turning = false
        over.send()
    }

    /// The turn asked for is not coming.
    @MainActor static func dropAsked() {
        asked = nil
        if running == 0 { finish() }
    }

    /// What the app allows now (read by AppDelegate).
    static var mask: UIInterfaceOrientationMask = .allButUpsideDown
    private static var watching = false
    /// How long the video takes to fill an iPad's screen; UI tests slow it.
    private static let growTime: Double = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestSlowTurn") { return 4 }
        #endif
        return 0.4
    }()

    private static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    /// Sideways (full screen) or upright. The screen stays that way until
    /// the phone itself is turned the same way; after that turning the phone
    /// works as usual again.
    @MainActor
    static func fullScreen(_ on: Bool) {
        // An iPad is not turned: the video grows to fill the screen as it is.
        if UIDevice.current.userInterfaceIdiom == .pad {
            guard NowPlaying.shared.padFullScreen != on else { return }
            began()
            // Over when the video stands still, not when it is nearly there.
            withAnimation(.spring(duration: growTime, bounce: 0), completionCriteria: .removed) {
                NowPlaying.shared.padFullScreen = on
            } completion: { ended() }
            return
        }
        watchDevice()
        mask = on ? .landscape : .portrait
        guard let scene else { return }
        if sideways != on || running > 0 {
            asked = on
            turning = true
        }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: on ? .landscapeRight : .portrait)) { error in
            log("Поворот экрана не вышел: \(error.localizedDescription)")
            Task { @MainActor in dropAsked() }
        }
    }

    private static func watchDevice() {
        guard !watching else { return }
        watching = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let o = UIDevice.current.orientation
                let reached = (mask == .landscape && o.isLandscape) || (mask == .portrait && o == .portrait)
                guard reached else { return }
                mask = .allButUpsideDown
                scene?.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
    }
}

/// Tells when the screen starts and stops turning, whoever turned it.
struct TurnWatcher: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Watcher { Watcher() }
    func updateUIViewController(_ vc: Watcher, context: Context) {}

    final class Watcher: UIViewController {
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            ScreenTurn.began()
            coordinator.animate(alongsideTransition: nil) { _ in ScreenTurn.ended() }
        }
    }
}

/// The double-tap mark: flat on the video's edge, its other side a curve
/// bulging toward the middle.
struct SideBulge: Shape {
    let leading: Bool

    func path(in r: CGRect) -> Path {
        var p = Path()
        let inner = r.width * 0.72
        if leading {
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.minX + inner, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.minX + inner, y: r.maxY),
                           control: CGPoint(x: r.maxX + r.width * 0.28, y: r.midY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - inner, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX - inner, y: r.maxY),
                           control: CGPoint(x: r.minX - r.width * 0.28, y: r.midY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        }
        p.closeSubpath()
        return p
    }
}

/// Taps by an edge of the video in a row: which way and how many.
struct TapSeek: Equatable {
    let forward: Bool
    let taps: Int
    var label: String { "\(forward ? "+" : "−")\(taps * 10)" }
}

/// The half circle by the edge with «+20 ››», as in YouTube. Always there,
/// empty: the circle and the count come and go each in its own way.
private struct TapSeekMark: View {
    let burst: TapSeek?
    let landscape: Bool

    var body: some View {
        GeometryReader { g in
            // The band reaches from the video's own edge to a curve facing
            // the middle: whole, never cut by a frame.
            let w = min(g.size.width * 0.38, landscape ? 300 : 190)
            ZStack {
                if let burst {
                    let side: Alignment = burst.forward ? .trailing : .leading
                    SideBulge(leading: !burst.forward)
                        .fill(Color.white.opacity(0.14))
                        .frame(width: w)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side)
                        .transition(.opacity)
                        .id(burst.forward ? "ahead" : "back")
                    count(burst)
                        .offset(x: burst.forward ? w * 0.08 : -w * 0.08)
                        .frame(width: w)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side)
                        .transition(.drop(from: UnitPoint(x: burst.forward ? 1 - w * 0.42 / g.size.width : w * 0.42 / g.size.width, y: 0.5)))
                        .id(burst.forward ? "+" : "−")
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .allowsHitTesting(false)
    }

    private func count(_ burst: TapSeek) -> some View {
        HStack(spacing: 6) {
            if !burst.forward { arrows(burst) }
            Text(burst.label)
                .font(.system(size: landscape ? 26 : 22, weight: .bold))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(burst.taps)))
                .fixedSize()
                .accessibilityIdentifier("player.tapSeek")
            if burst.forward { arrows(burst) }
        }
        .foregroundStyle(.white)
        // Read on a white picture too.
        .shadow(color: .black.opacity(0.6), radius: 1.5)
        .shadow(color: .black.opacity(0.5), radius: 6)
    }

    /// One more with every tap, up to three.
    private func arrows(_ burst: TapSeek) -> some View {
        HStack(spacing: 1) {
            ForEach(0..<min(3, burst.taps), id: \.self) { _ in
                Image(systemName: burst.forward ? "chevron.right" : "chevron.left")
                    .font(.system(size: landscape ? 17 : 15, weight: .bold))
                    .transition(.drop)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Swells out of a blur and melts back into it, like a drop.
private struct Drop: ViewModifier {
    let out: Bool
    var anchor = UnitPoint.center
    func body(content: Content) -> some View {
        content
            .scaleEffect(out ? 0.4 : 1, anchor: anchor)
            .blur(radius: out ? 8 : 0)
            .opacity(out ? 0 : 1)
    }
}

private extension AnyTransition {
    static var drop: AnyTransition { drop(from: .center) }
    static func drop(from anchor: UnitPoint) -> AnyTransition {
        .modifier(active: Drop(out: true, anchor: anchor), identity: Drop(out: false, anchor: anchor))
    }
}

/// Press and hold on the video, then slide. A UIKit long press, so the
/// buttons over the video keep their taps (a SwiftUI long press sequenced
/// with a drag took them).
struct HoldToSeek: UIGestureRecognizerRepresentable {
    let handle: (UIGestureRecognizer.State, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let r = UILongPressGestureRecognizer()
        r.minimumPressDuration = 0.4
        r.allowableMovement = 12
        return r
    }

    func handleUIGestureRecognizerAction(_ r: UILongPressGestureRecognizer, context: Context) {
        handle(r.state, context.converter.localLocation.x)
    }
}

enum ControlsFade {
    /// How long the buttons take to come or go. UI tests stretch it with
    /// «-UITestSlowFade», to turn the screen while they are half there.
    static let seconds: Double = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestSlowFade") { return 2 }
        #endif
        return 0.2
    }()
}

/// The player's own buttons over the video, as in YouTube: they show on a
/// tap and hide by themselves while the video plays.
struct PlayerControls: View {
    let model: PlayerModel
    let landscape: Bool
    @Binding var shown: Bool
    /// The line under the video stays without the buttons: taps move the time.
    @Binding var holdsLine: Bool
    let collapse: () -> Void

    @State private var hideTask: Task<Void, Never>?
    /// Asked for during a turn of the screen: done once it is over.
    @State private var wanted: Bool?
    /// The speed list is open: the controls wait for it to close.
    @State private var menuOpen = false
    /// The same for the AirPlay list.
    @State private var routesOpen = false
    /// Taps by an edge that move the time, while they go on.
    @State private var burst: TapSeek?
    /// The last tap on its own: a second one soon after starts the seeking.
    @State private var first: (forward: Bool, at: Date)?
    @State private var tapTask: Task<Void, Never>?
    /// Two taps closer than this are a double tap.
    private static let pair: Double = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestSlowPair") { return 2 }
        #endif
        return 0.25
    }()
    /// The mark goes away this long after the last tap; UI tests, slower to
    /// tap, stretch it.
    private static let burstEnds: Double = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestSlowTaps") { return 5 }
        #endif
        return 0.8
    }()
    /// Where a long press started a fine seek: the time and finger x.
    @State private var fineStart: (time: Double, x: CGFloat)?

    private var side: CGFloat { landscape ? 44 : 10 }
    /// The buttons grow with the screen: a little on a phone, more on an iPad.
    private var k: CGFloat { UIDevice.current.userInterfaceIdiom == .pad ? 1.25 : 1.1 }
    /// Above the line under the video, which takes its own touches.
    private var bottom: CGFloat { landscape ? 60 : 24 }

    var body: some View {
        ZStack {
            // A tap anywhere on the video shows or hides the buttons; two
            // and more on a side go 10 s each, as in YouTube;
            // press and hold, then slide, to seek finely.
            GeometryReader { g in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap(at: $0.location.x, width: g.size.width) })
                    .gesture(HoldToSeek { phase, x in fineSeek(phase, x: x, width: g.size.width) })
            }

            TapSeekMark(burst: burst, landscape: landscape)

            // Only under the finger on the line: the buttons come over the
            // picture as it is.
            Color.black.opacity(model.isScrubbing ? 0.24 : 0)
                .allowsHitTesting(false)

            if shown && !model.isScrubbing {
                buttons
                    // On their way out they would go under the shade.
                    .zIndex(1)
                    .transition(.opacity)
            } else if model.isWaiting, !model.isScrubbing, burst == nil {
                ProgressView()
                    .tint(.white)
                    .controlSize(.large)
                    .allowsHitTesting(false)
            }

            if !model.isScrubbing, (shown || skipPart != nil && burst == nil) {
                bottomBar
                    .padding(.horizontal, side)
                    .padding(.bottom, bottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .zIndex(1)
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: ControlsFade.seconds), value: shown)
        .animation(.easeInOut(duration: 0.2), value: model.activeSkip)
        .animation(.easeInOut(duration: 0.15), value: model.isScrubbing)
        .onChange(of: model.isPlaying) { _, playing in
            // Stopped for a moment by a jump is no pause.
            if playing { hideLater() } else if burst == nil, !model.seeking { show() }
        }
        .onChange(of: model.isScrubbing) { _, active in
            if active { hideTask?.cancel() } else { hideLater() }
        }
        .onAppear { if !model.isPlaying { shown = true } }
        .onReceive(ScreenTurn.over) {
            // A tap made meanwhile counts now; shown, the buttons have their
            // three seconds from here.
            if let on = wanted { shown = on }
            wanted = nil
            hideLater()
        }
    }

    /// A tap on the video at `x` shows or hides the buttons at the touch. By
    /// an edge the second of two goes 10 s, and so does each one after it;
    /// the buttons go away meanwhile and stay away until a tap on its own.
    private func tap(at x: CGFloat, width: CGFloat) {
        let forward = x > width / 2
        if burst != nil { return seek(forward) }
        if let first, first.forward == forward, Date().timeIntervalSince(first.at) < Self.pair { return seek(forward) }
        let on = wanted ?? shown
        first = (forward, Date())
        tapTask?.cancel()
        guard on else {
            holdsLine = false
            return show()
        }
        // The line waits to see whether the time is about to move.
        holdsLine = true
        put(false)
        hideTask?.cancel()
        tapTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.pair * 1_000_000_000))
            guard !Task.isCancelled else { return }
            holdsLine = false
        }
    }

    private func seek(_ forward: Bool) {
        guard model.length > 0 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        model.jump(forward ? 10 : -10)
        hideTask?.cancel()
        holdsLine = true
        put(false)
        first = nil
        withAnimation(.spring(duration: 0.35, bounce: 0.3)) {
            burst = TapSeek(forward: forward, taps: burst?.forward == forward ? (burst?.taps ?? 0) + 1 : 1)
        }
        tapTask?.cancel()
        tapTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.burstEnds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.4, bounce: 0)) { burst = nil }
            holdsLine = false
        }
    }

    /// Hold still for a moment, then slide: the time moves as on the line
    /// under the video (its width is the whole episode), from where it was.
    private func fineSeek(_ phase: UIGestureRecognizer.State, x: CGFloat, width: CGFloat) {
        guard model.length > 0, width > 0 else { return }
        switch phase {
        case .began:
            fineStart = (model.position, x)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            model.scrub(to: model.position, final: false)
        case .changed:
            guard let start = fineStart else { return }
            let t = start.time + Double((x - start.x) / width) * model.length
            model.scrub(to: min(max(0, t), model.length - 0.5), final: false)
        case .ended:
            defer { fineStart = nil }
            guard fineStart != nil, let t = model.scrubbing else { model.scrubbing = nil; return }
            model.scrub(to: t, final: true)
        default:
            fineStart = nil
            model.scrubbing = nil
        }
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// The AirPlay glyph is drawn here, so it moves and fades with the
    /// player; the system button that opens the list is a see-through UIKit
    /// view over the whole screen, put on it (inside SwiftUI iOS opened its
    /// list by the far corner).
    private var routePicker: some View {
        AirPlaySpot(size: 34 * k, live: shown && !model.isScrubbing)
            .onAppear { AirPlayButton.shared.opened = { routesOpen = $0 } }
    }

    private var skipPart: SkipSegment? {
        guard let part = model.activeSkip, !model.skipsByItself(part) else { return nil }
        return part
    }

    private var buttons: some View {
        ZStack {
            VStack {
                HStack(alignment: .top) {
                    Spacer()
                    if isPad {
                        // On an iPad the AirPlay list opens by the button and
                        // its effect takes the glass under it: AirPlay has its own.
                        HStack(spacing: 8) {
                            routePicker
                                .glassBehind(Circle(), interactive: false)
                            HStack(spacing: 4) {
                                subtitlesButton
                                speedMenu
                            }
                            .padding(.horizontal, 4)
                            .glassBehind(Capsule(), interactive: false)
                        }
                    } else {
                        HStack(spacing: 4) {
                            routePicker
                            subtitlesButton
                            speedMenu
                        }
                        .padding(.horizontal, 4)
                        .glassBehind(Capsule(), interactive: false)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, side)
            .padding(.top, landscape ? 16 : 10)

            // The same size in full screen and out of it: only the gaps grow.
            HStack(spacing: (landscape ? 56 : 34) * k) {
                round("gobackward.10", size: 42 * k) { model.jump(-10); hideLater() }
                    .accessibilityIdentifier("player.back10")
                round(model.isPlaying ? "pause.fill" : "play.fill", size: 56 * k, weight: .bold) {
                    model.togglePlay()
                }
                .accessibilityLabel(model.isPlaying ? "Пауза" : "Смотреть")
                .accessibilityIdentifier("player.playPause")
                round("goforward.10", size: 42 * k) { model.jump(10); hideLater() }
                    .accessibilityIdentifier("player.forward10")
            }
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if shown {
                timeLabel
            }
            Spacer(minLength: 0)
            // «Skip» stands to the left of the full-screen button, in the
            // corner while that one is hidden. Above it, it lay on «10 s».
            if let part = skipPart {
                Button {
                    model.skip(part)
                } label: {
                    Label("Пропустить", systemImage: "forward.fill")
                        .font(.system(size: 12 * k, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12 * k)
                        .frame(height: 34 * k)
                        .contentShape(Capsule())
                }
                .glass(Capsule(), interactive: false)
                .transition(.opacity)
                .accessibilityLabel(part.title)
                .accessibilityIdentifier("player.skip")
            }
            if shown {
                Button {
                    log("Кнопка полного экрана: \(landscape ? "выйти" : "войти")")
                    ScreenTurn.fullScreen(!landscape)
                    hideLater()
                } label: {
                    Image(systemName: landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14 * k, weight: .semibold))
                        .frame(width: 34 * k, height: 34 * k)
                        .contentShape(Circle())
                }
                .glass(Circle(), interactive: false)
                .accessibilityLabel(landscape ? "Свернуть" : "Во весь экран")
                .accessibilityIdentifier("player.fullScreen")
            }
        }
    }

    private var timeLabel: some View {
        let now = model.position
        let text = model.length > 0
            ? "\(Timecode.display(now)) / \(Timecode.display(model.length))"
            : Timecode.display(now)
        return Text(text)
            .font(.system(size: 12 * k, weight: .semibold))
            .monospacedDigit()
            .fixedSize()
            .padding(.horizontal, 10 * k)
            .frame(height: 34 * k)
            .glass(Capsule(), interactive: false)
            .accessibilityIdentifier("player.time")
    }

    /// Subtitles on or off; dimmed when the version has none.
    private var subtitlesButton: some View {
        Button {
            model.toggleSubtitles()
            hideLater()
        } label: {
            Image(systemName: model.subtitlesOn ? "captions.bubble.fill" : "captions.bubble")
                .font(.system(size: 15 * k, weight: .semibold))
                .frame(width: 34 * k, height: 34 * k)
                .contentShape(Rectangle())
        }
        .disabled(model.cues.isEmpty)
        .opacity(model.cues.isEmpty ? 0.4 : 1)
        .accessibilityLabel(model.subtitlesOn ? "Выключить субтитры" : "Включить субтитры")
        .accessibilityIdentifier("player.subtitles")
    }

    /// The speed now, e.g. «1×»: a small list of speeds by the button, sized
    /// to its rows. While it is open the controls stay on screen.
    private var speedMenu: some View {
        Button { menuOpen = true } label: {
            Text("\(model.speed.formatted())×")
                .font(.system(size: 14 * k, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                // «1,25×» keeps the same room at its sides as «1×».
                .padding(.horizontal, 8 * k)
                .frame(minWidth: 34 * k, minHeight: 34 * k)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Скорость")
        .accessibilityValue("\(model.speed.formatted())×")
        .accessibilityIdentifier("player.speed")
        .background {
            PlainPopover(isPresented: $menuOpen, size: SpeedList.size) {
                SpeedList(model: model) { menuOpen = false }
            }
        }
        .onChange(of: menuOpen || routesOpen) { _, open in
            if open { hideTask?.cancel(); put(true) } else { hideLater() }
        }
    }

    /// The glass lies on the button, not inside its label, and the whole
    /// circle takes the press: with glass in the label iOS 26 lost presses.
    private func round(_ icon: String, size: CGFloat, weight: Font.Weight = .semibold, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: weight))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .glass(Circle(), interactive: false)
    }

    /// Shows or hides the buttons, after the turn if the screen is turning.
    private func put(_ on: Bool) {
        if ScreenTurn.turning { wanted = on } else { shown = on }
    }

    private func show() {
        put(true)
        hideLater()
    }

    /// Hidden after 3 s while the video plays.
    private func hideLater() {
        hideTask?.cancel()
        guard shown else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            // Up during a turn, the time starts anew once it is over.
            guard !Task.isCancelled, !ScreenTurn.turning else { return }
            guard model.isPlaying, !model.isScrubbing, !menuOpen, !routesOpen else { return }
            put(false)
        }
    }
}

/// The speeds, in the same small popover as the quality list.
struct SpeedList: View {
    let model: PlayerModel
    let done: () -> Void
    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    static let size = CGSize(width: 136, height: CGFloat(speeds.count) * 40 + 12)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Self.speeds, id: \.self) { s in
                Button {
                    model.setSpeed(s)
                    done()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tint)
                            .opacity(s == model.speed ? 1 : 0)
                            .frame(width: 16)
                        Text(s == 1 ? "Обычная" : "\(s.formatted())×")
                            .font(.body.monospacedDigit())
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(width: 136, height: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }
}

/// The system popover without its arrow, just under the view it is the
/// background of. SwiftUI's own popover always draws the arrow.
struct PlainPopover<Content: View>: UIViewRepresentable {
    @Binding var isPresented: Bool
    let size: CGSize
    @ViewBuilder let content: () -> Content

    @MainActor
    final class Coordinator: NSObject, UIPopoverPresentationControllerDelegate {
        var host: UIViewController?
        var closed: () -> Void = {}
        /// The drop of glass on the button the list flows out of and back into.
        private var drop: UIVisualEffectView?

        /// As the AirPlay list opens on iOS 26; before that it fades in.
        func flow(_ host: UIViewController, from v: UIView) {
            guard #available(iOS 26.0, *) else { return }
            drop?.removeFromSuperview()
            let d = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
            d.cornerConfiguration = .capsule()
            d.frame = v.bounds
            v.addSubview(d)
            v.layoutIfNeeded()
            drop = d
            host.preferredTransition = .zoom { [weak d] _ in d }
        }

        /// The list goes back into the button itself: its drop's glass is
        /// gone before it gets there. Left till the end of the system's
        /// animation, it lay on «1×» as an empty circle for a second.
        func flowsBack() { drop?.effect = nil }

        func flowedBack() {
            drop?.removeFromSuperview()
            drop = nil
        }

        // A popover on the iPhone too, not a sheet.
        func adaptivePresentationStyle(for controller: UIPresentationController,
                                       traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

        func presentationControllerWillDismiss(_ controller: UIPresentationController) { flowsBack() }

        func presentationControllerDidDismiss(_ controller: UIPresentationController) {
            host = nil
            flowedBack()
            closed()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ v: UIView, context: Context) {
        let c = context.coordinator
        c.closed = { isPresented = false }
        if isPresented, c.host == nil {
            var next: UIResponder? = v
            while let r = next, !(r is UIViewController) { next = r.next }
            guard let owner = next as? UIViewController else { return }
            let host = UIHostingController(rootView: content().tint(.accentColor))
            host.modalPresentationStyle = .popover
            host.preferredContentSize = size
            host.view.backgroundColor = .clear
            if let pop = host.popoverPresentationController {
                pop.delegate = c
                pop.permittedArrowDirections = []
                pop.sourceView = v
                // Without an arrow it is centred on this point.
                pop.sourceRect = CGRect(x: v.bounds.midX, y: v.bounds.maxY + 8 + size.height / 2, width: 0, height: 0)
            }
            c.host = host
            c.flow(host, from: v)
            owner.present(host, animated: true)
        } else if !isPresented, let host = c.host {
            c.host = nil
            c.flowsBack()
            host.dismiss(animated: true) { c.flowedBack() }
        }
    }

    static func dismantleUIView(_ v: UIView, coordinator: Coordinator) {
        coordinator.host?.dismiss(animated: false)
        coordinator.host = nil
    }
}

/// The AirPlay glyph over the video. It is plain SwiftUI, so every frame of
/// opening, shrinking and fading takes it along with the other buttons.
private struct AirPlaySpot: View {
    let size: CGFloat
    /// The buttons are fully on the open player: the system button lies on it.
    let live: Bool

    var body: some View {
        let now = NowPlaying.shared
        let still: Bool = live && now.expanded && now.progress == 0 && now.dismissal == .none
        Image(systemName: "airplay.video")
            .font(.system(size: size * 0.42, weight: .regular))
            .accessibilityHidden(true)
            .foregroundStyle(AirPlayButton.shared.active ? Color(uiColor: .systemPurple) : .white)
            .frame(width: size, height: size)
            .background {
                GeometryReader { g in
                    let f: CGRect? = still ? g.frame(in: .global) : nil
                    Color.clear
                        .onAppear { AirPlayButton.shared.place(f) }
                        .onChange(of: f) { _, f in AirPlayButton.shared.place(f) }
                }
            }
            .onDisappear { AirPlayButton.shared.place(nil) }
    }
}

/// The system AirPlay button, see-through: the glyph under it is drawn by
/// SwiftUI. It lies on the root view only while the player stands open.
@MainActor
@Observable
final class AirPlayButton: NSObject, AVRoutePickerViewDelegate {
    static let shared = AirPlayButton()
    /// The list opened or closed: the player's buttons stay while it is open.
    @ObservationIgnored var opened: (Bool) -> Void = { _ in }
    /// Sound or video goes to another device: the glyph turns violet.
    private(set) var active = false
    /// The list is on screen: it shows what plays from the system's card.
    @ObservationIgnored private(set) var listOpen = false

    @ObservationIgnored private lazy var picker: AVRoutePickerView = {
        let v = AVRoutePickerView()
        v.tintColor = .clear
        v.activeTintColor = .clear
        v.prioritizesVideoDevices = true
        v.delegate = self
        v.accessibilityLabel = "AirPlay"
        return v
    }()

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { AirPlayButton.shared.checkRoute() } }
        checkRoute()
    }

    private func checkRoute() {
        let on: Bool = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
        if on != active {
            active = on
            SystemNowPlaying.shared.refresh()
        }
    }

    /// The spot in window coordinates; nil takes the button away.
    func place(_ frame: CGRect?) {
        guard let frame, frame.width > 0,
              let host = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first?.keyWindow?.rootViewController?.view else {
            picker.removeFromSuperview()
            return
        }
        if picker.superview !== host { host.addSubview(picker) } else { host.bringSubviewToFront(picker) }
        picker.frame = host.convert(frame, from: nil)
    }

    nonisolated func routePickerViewWillBeginPresentingRoutes(_ v: AVRoutePickerView) {
        MainActor.assumeIsolated {
            log("Список AirPlay открыт: кнопка \(v.convert(v.bounds, to: nil).integral) в окне \(v.window?.bounds.integral ?? .zero)")
            listOpen = true
            SystemNowPlaying.shared.refresh()
            opened(true)
        }
    }

    nonisolated func routePickerViewDidEndPresentingRoutes(_ v: AVRoutePickerView) {
        MainActor.assumeIsolated {
            log("Список AirPlay закрыт")
            listOpen = false
            SystemNowPlaying.shared.refresh()
            opened(false)
        }
    }
}

/// The line under the video: what was watched, the parts to skip in colour,
/// and seeking by a tap or a drag (it grows thicker under the finger).
struct PlayerScrubber: View {
    let model: PlayerModel
    let landscape: Bool
    /// The buttons are on screen: the knob shows.
    let controlsShown: Bool

    static func color(_ kind: SkipSegment.Kind) -> Color {
        switch kind {
        // Apart from the app's violet, which shows what was watched.
        // Neighbours of the violet (#996EEA): orchid and periwinkle, soft lavender for splashes.
        case .intro, .outro: return Color(red: 0.74, green: 0.70, blue: 0.86)
        case .opening: return Color(red: 0.85, green: 0.55, blue: 0.85)
        case .ending: return Color(red: 0.50, green: 0.62, blue: 0.95)
        case .recap: return Color(red: 0.94, green: 0.62, blue: 0.30)
        }
    }

    private var thick: Bool { model.isScrubbing }
    /// The knob's fade, and whether the buttons are all the way there. Until
    /// they are, the line is the one drawing that rides with the video: a
    /// full screen while they came tore the parts off it (2.57.4).
    @State private var knob: Double = 0
    @State private var settled = false
    /// Counts the fades: only the last one's end settles the line.
    @State private var fades = 0
    private var parts: Bool { (controlsShown && settled) || thick }
    /// Where the finger can catch the line: higher than the line itself.
    private let touch: CGFloat = 26

    private func chapterLabel(at t: Double) -> String? {
        guard let seg = model.playSkips.first(where: { t >= $0.from && t <= $0.to }) else { return nil }
        switch seg.kind {
        case .intro, .outro: return "Заставка"
        case .opening: return "Опенинг"
        case .ending: return "Эндинг"
        case .recap: return "Пересказ"
        }
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let length = max(model.length, 1)
            let now = model.scrubbing ?? model.position
            let lineHeight: CGFloat = thick ? 7 : (landscape ? 4 : 3)
            let skips = model.playSkips
            ZStack(alignment: .bottomLeading) {
                Group {
                    if parts {
                        // With the buttons: the parts take their new length at
                        // once and turn with the screen, as in 2.55.
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.28))
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: w * CGFloat(min(1, max(0, now / length))))
                            ForEach(skips, id: \.self) { s in
                                Rectangle()
                                    .fill(Self.color(s.kind))
                                    // Pale: a mark of another release, only offered.
                                    .opacity(s.isHint ? 0.45 : 1)
                                    .frame(width: max(2, w * CGFloat((s.to - s.from) / length)))
                                    .offset(x: w * CGFloat(max(0, s.from) / length))
                            }
                        }
                        // One drawing gives way to the other at once, never
                        // both at a time (2.57.4).
                        .transition(.identity)
                    } else {
                        // Without them: one drawing that stretches with the
                        // video's edge, so it rides along with the turn.
                        Canvas { ctx, size in
                            let full = size.width
                            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(0.28)))
                            let watched = full * CGFloat(min(1, max(0, now / length)))
                            ctx.fill(Path(CGRect(x: 0, y: 0, width: watched, height: size.height)), with: .color(.accentColor))
                            for s in skips {
                                let x = full * CGFloat(max(0, s.from) / length)
                                let width = max(2, full * CGFloat((s.to - s.from) / length))
                                ctx.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)),
                                         with: .color(Self.color(s.kind).opacity(s.isHint ? 0.45 : 1)))
                            }
                        }
                        .transition(.identity)
                    }
                }
                .frame(height: lineHeight)
                .clipShape(RoundedRectangle(cornerRadius: landscape ? 2 : 0))

                // The knob alone fades with the buttons.
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: thick ? 16 : 12, height: thick ? 16 : 12)
                    .shadow(color: .black.opacity(0.4), radius: 2)
                    .offset(x: w * CGFloat(min(1, max(0, now / length))) - (thick ? 8 : 6),
                            y: (thick ? 8 : 6) - lineHeight / 2)
                    .opacity(thick ? 1 : knob)

                if let t = model.scrubbing {
                    HStack(spacing: 6) {
                        Text(Timecode.display(t))
                            .monospacedDigit()
                            .fontWeight(.bold)
                        if let chapter = chapterLabel(at: t) {
                            Text(chapter)
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.65), in: Capsule())
                    .fixedSize()
                    .position(x: w / 2, y: -18)
                }
            }
            .frame(width: w, height: touch, alignment: .bottomLeading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard model.length > 0 else { return }
                        let t = Double(min(max(0, v.location.x / w), 1)) * model.length
                        if !model.isScrubbing { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                        model.scrub(to: t, final: false)
                    }
                    .onEnded { v in
                        guard model.length > 0 else { model.scrubbing = nil; return }
                        let t = Double(min(max(0, v.location.x / w), 1)) * model.length
                        model.scrub(to: min(t, model.length - 0.5), final: true)
                    }
            )
            .animation(.easeOut(duration: 0.15), value: thick)
        }
        .frame(height: 26)
        .onAppear {
            knob = controlsShown ? 1 : 0
            settled = controlsShown
        }
        .onChange(of: controlsShown) { _, on in
            settled = false
            fades += 1
            let fade = fades
            withAnimation(.easeOut(duration: ControlsFade.seconds)) {
                knob = on ? 1 : 0
            } completion: {
                // Not during a turn: the new drawing would stand where the
                // turn ends while the video is still on its way (2.57.13).
                if fade == fades, !ScreenTurn.turning { settled = on }
            }
        }
        .onReceive(ScreenTurn.over) {
            if settled != controlsShown { settled = controlsShown }
        }
        .accessibilityElement()
        .accessibilityLabel("Перемотка")
        .accessibilityValue(Timecode.display(model.position))
        .accessibilityAdjustableAction { dir in
            model.jump(dir == .increment ? 10 : -10)
        }
    }
}
