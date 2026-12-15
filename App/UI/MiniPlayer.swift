import AVFoundation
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
            model?.stop()
            model = PlayerModel(anime: anime, episodes: episodes, episode: start)
        }
        drag = 0
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { expanded = true }
    }

    func expand() {
        guard model != nil else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
            drag = 0
            expanded = true
        }
    }

    func collapse() {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
            drag = 0
            expanded = false
        }
    }

    /// Closes the player; picture in picture, if on, keeps going by itself.
    func close() {
        model?.screenDisappeared()
        withAnimation(.easeOut(duration: 0.2)) {
            model = nil
            expanded = false
            drag = 0
        }
    }

    func dragChanged(_ dy: CGFloat) {
        guard expanded else { return }
        drag = max(0, dy)
    }

    func dragEnded(_ dy: CGFloat, velocity: CGFloat) {
        guard expanded else { return }
        if dy > 140 || (dy > 40 && velocity > 700) {
            collapse()
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { drag = 0 }
        }
    }
}

/// Sits over the tabs: the full watch screen, or the small window.
struct PlayerHost: View {
    private var now: NowPlaying { NowPlaying.shared }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                if let model = now.model {
                    // Kept in place while small, so the system player, its
                    // picture in picture and Kodik keep running.
                    PlayerScreen(model: model)
                        .id(ObjectIdentifier(model))
                        .offset(y: now.expanded ? now.drag : geo.size.height + geo.safeAreaInsets.bottom + 40)
                        .opacity(now.expanded ? 1 - min(now.drag / 900, 0.35) : 0)
                        .allowsHitTesting(now.expanded)
                        .accessibilityHidden(!now.expanded)

                    if !now.expanded {
                        MiniPlayer(model: model)
                            .padding(.trailing, 12)
                            .padding(.bottom, 76)
                            .transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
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
                PlayerLayerView(player: model.player)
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

/// A second view of the same video, for the small window.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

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
        return v
    }

    func updateUIView(_ v: LayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}
