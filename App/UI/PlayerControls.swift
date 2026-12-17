import AVKit
import SwiftUI

/// Turns the screen for the player's full screen button.
@MainActor
enum ScreenTurn {
    /// What the app allows now (read by AppDelegate).
    static var mask: UIInterfaceOrientationMask = .allButUpsideDown
    private static var watching = false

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
            withAnimation(.spring(duration: 0.4, bounce: 0)) { NowPlaying.shared.padFullScreen = on }
            return
        }
        watchDevice()
        mask = on ? .landscape : .portrait
        guard let scene else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: on ? .landscapeRight : .portrait)) { error in
            log("Поворот экрана не вышел: \(error.localizedDescription)")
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

/// The player's own buttons over the video, as in YouTube: they show on a
/// tap and hide by themselves while the video plays.
struct PlayerControls: View {
    let model: PlayerModel
    let landscape: Bool
    @Binding var shown: Bool
    let collapse: () -> Void

    @State private var hideTask: Task<Void, Never>?
    /// The speed list is open: the controls wait for it to close.
    @State private var menuOpen = false
    /// The «« 10 с » mark after a double tap: side, seconds so far, when.
    @State private var flash: (forward: Bool, seconds: Int, at: Date)?
    @State private var flashTask: Task<Void, Never>?
    /// Where a long press started a fine seek: the time and finger x.
    @State private var fineStart: (time: Double, x: CGFloat)?

    private var side: CGFloat { landscape ? 44 : 10 }
    /// Above the line under the video, which takes its own touches.
    private var bottom: CGFloat { landscape ? 60 : 24 }

    var body: some View {
        ZStack {
            // A tap anywhere on the video shows or hides the buttons; a
            // double tap on a side goes 10 s back or ahead, as in YouTube;
            // press and hold, then slide, to seek finely.
            GeometryReader { g in
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2, coordinateSpace: .local) { p in
                        doubleTap(forward: p.x > g.size.width / 2)
                    }
                    .onTapGesture { toggle() }
                    .gesture(HoldToSeek { phase, x in fineSeek(phase, x: x, width: g.size.width) })
            }

            if let f = flash {
                seekFlash(f)
            }

            if shown && !model.isScrubbing {
                Color.black.opacity(0.32)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                buttons
                    .transition(.opacity)
            } else if model.isScrubbing {
                Color.black.opacity(0.24)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            } else if model.isWaiting {
                ProgressView()
                    .tint(.white)
                    .controlSize(.large)
                    .allowsHitTesting(false)
            }

            if !model.isScrubbing, (shown || skipPart != nil) {
                bottomBar
                    .padding(.horizontal, side)
                    .padding(.bottom, bottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: shown)
        .animation(.easeInOut(duration: 0.2), value: model.activeSkip)
        .animation(.easeInOut(duration: 0.15), value: model.isScrubbing)
        .onChange(of: model.isPlaying) { _, playing in
            if playing { hideLater() } else { show() }
        }
        .onChange(of: model.isScrubbing) { _, active in
            if active { hideTask?.cancel() } else { hideLater() }
        }
        .onAppear { if !model.isPlaying { shown = true } }
    }

    private func doubleTap(forward: Bool) {
        guard model.length > 0 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        model.jump(forward ? 10 : -10)
        let soFar = (flash?.forward == forward) ? (flash?.seconds ?? 0) : 0
        flash = (forward, soFar + 10, Date())
        flashTask?.cancel()
        flashTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { flash = nil }
        }
    }

    private func seekFlash(_ f: (forward: Bool, seconds: Int, at: Date)) -> some View {
        GeometryReader { g in
            // The band reaches from the video's own edge to a curve facing
            // the middle, as in YouTube: whole, never cut by a frame.
            let w = min(g.size.width * 0.38, landscape ? 300 : 190)
            ZStack {
                SideBulge(leading: !f.forward)
                    .fill(Color.white.opacity(0.14))
                VStack(spacing: 4) {
                    Image(systemName: f.forward ? "forward.fill" : "backward.fill")
                        .font(.system(size: 20, weight: .semibold))
                    Text("\(f.seconds) с")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
                .offset(x: f.forward ? w * 0.08 : -w * 0.08)
            }
            .frame(width: w, height: g.size.height)
            .frame(maxWidth: .infinity, alignment: f.forward ? .trailing : .leading)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
        .id(f.forward)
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

    private var skipPart: SkipSegment? {
        guard let part = model.activeSkip, !model.skipsByItself(part) else { return nil }
        return part
    }

    private var buttons: some View {
        ZStack {
            VStack {
                HStack(alignment: .top) {
                    Spacer()
                    HStack(spacing: 4) {
                        RoutePicker()
                            .frame(width: 34, height: 34)
                        speedMenu
                    }
                    .padding(.horizontal, 4)
                    .glass(Capsule())
                }
                Spacer()
            }
            .padding(.horizontal, side)
            .padding(.top, landscape ? 16 : 10)

            HStack(spacing: landscape ? 56 : 34) {
                round("gobackward.10", size: landscape ? 48 : 42) { model.jump(-10); hideLater() }
                round(model.isPlaying ? "pause.fill" : "play.fill", size: landscape ? 64 : 56, weight: .bold) {
                    model.togglePlay()
                }
                round("goforward.10", size: landscape ? 48 : 42) { model.jump(10); hideLater() }
            }
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .center, spacing: 8) {
            if shown {
                timeLabel
            }
            if let part = skipPart {
                Button {
                    model.skip(part)
                } label: {
                    Label(part.title, systemImage: "forward.fill")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .glass(Capsule())
                }
                .transition(.opacity)
            }
            Spacer(minLength: 0)
            if shown {
                Button {
                    ScreenTurn.fullScreen(!landscape)
                    hideLater()
                } label: {
                    Image(systemName: landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .glass(Circle())
                }
            }
        }
    }

    private var timeLabel: some View {
        let now = model.position
        let text = model.length > 0
            ? "\(Timecode.display(now)) / \(Timecode.display(model.length))"
            : Timecode.display(now)
        return Text(text)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .glass(Capsule())
    }

    private var speedMenu: some View {
        // UIKit's menu button, because only it says when its menu opens and
        // closes: while the list is open the controls stay on screen.
        SpeedMenuButton(speed: model.speed,
                        pick: { model.setSpeed($0) },
                        opened: { open in
                            menuOpen = open
                            if open { hideTask?.cancel(); shown = true } else { hideLater() }
                        })
            .frame(width: 34, height: 34)
    }

    private func round(_ icon: String, size: CGFloat, weight: Font.Weight = .semibold, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: weight))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .glass(Circle())
        }
    }

    private func toggle() {
        if shown { shown = false; hideTask?.cancel() } else { show() }
    }

    private func show() {
        shown = true
        hideLater()
    }

    /// Hidden after 3 s while the video plays.
    private func hideLater() {
        hideTask?.cancel()
        guard shown else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, model.isPlaying, !model.isScrubbing, !menuOpen else { return }
            shown = false
        }
    }
}

/// The «…» button with the speed list. It tells when the list opens and
/// closes, so the controls don't hide from under it.
struct SpeedMenuButton: UIViewRepresentable {
    let speed: Float
    let pick: (Float) -> Void
    let opened: (Bool) -> Void

    final class Button: UIButton {
        var opened: (Bool) -> Void = { _ in }

        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                             willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                             animator: UIContextMenuInteractionAnimating?) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            opened(true)
        }

        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                             willEndFor configuration: UIContextMenuConfiguration,
                                             animator: UIContextMenuInteractionAnimating?) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            opened(false)
        }
    }

    func makeUIView(context: Context) -> Button {
        let b = Button(type: .system)
        b.setImage(UIImage(systemName: "ellipsis",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)), for: .normal)
        b.tintColor = .white
        b.showsMenuAsPrimaryAction = true
        b.accessibilityLabel = "Скорость"
        update(b)
        return b
    }

    func updateUIView(_ b: Button, context: Context) { update(b) }

    private func update(_ b: Button) {
        b.opened = opened
        let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
        let items = speeds.map { s in
            UIAction(title: s == 1 ? "Обычная" : "\(s.formatted())×", state: s == speed ? .on : .off) { _ in pick(s) }
        }
        b.menu = UIMenu(title: "Скорость", options: .singleSelection, children: items)
    }
}

/// The AirPlay button.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .systemPurple
        v.prioritizesVideoDevices = true
        return v
    }

    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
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
        }
    }

    private var thick: Bool { model.isScrubbing }
    /// Where the finger can catch the line: higher than the line itself.
    private let touch: CGFloat = 26

    private func chapterLabel(at t: Double) -> String? {
        guard let seg = model.skips.first(where: { t >= $0.from && t <= $0.to }) else { return nil }
        switch seg.kind {
        case .intro, .outro: return "Заставка"
        case .opening: return "Опенинг"
        case .ending: return "Эндинг"
        }
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let length = max(model.length, 1)
            let now = model.scrubbing ?? model.position
            let lineHeight: CGFloat = thick ? 7 : (landscape ? 4 : 3)
            ZStack(alignment: .bottomLeading) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.28))
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: w * CGFloat(min(1, max(0, now / length))))
                    ForEach(model.skips, id: \.self) { s in
                        Rectangle()
                            .fill(Self.color(s.kind))
                            .frame(width: max(2, w * CGFloat((s.to - s.from) / length)))
                            .offset(x: w * CGFloat(max(0, s.from) / length))
                    }
                }
                .frame(height: lineHeight)
                .clipShape(RoundedRectangle(cornerRadius: landscape ? 2 : 0))

                if controlsShown || thick {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: thick ? 16 : 12, height: thick ? 16 : 12)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .offset(x: w * CGFloat(min(1, max(0, now / length))) - (thick ? 8 : 6),
                                y: (thick ? 8 : 6) - lineHeight / 2)
                        .transition(.opacity)
                }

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
            .animation(.easeOut(duration: 0.2), value: controlsShown)
        }
        .frame(height: 26)
        .accessibilityElement()
        .accessibilityLabel("Перемотка")
        .accessibilityValue(Timecode.display(model.position))
        .accessibilityAdjustableAction { dir in
            model.jump(dir == .increment ? 10 : -10)
        }
    }
}
