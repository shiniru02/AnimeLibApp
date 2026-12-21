import AVFoundation
import MediaPlayer
import UIKit

/// The system's «Сейчас играет» card (Dynamic Island, lock screen, Control
/// Center, the AirPlay list): filled while the video plays, in picture in
/// picture and in the app, except over the open player (the island would
/// cover it) unless the AirPlay list is open or the video is on a TV;
/// the buttons of AirPods and headsets work everywhere.
@MainActor
final class SystemNowPlaying {
    static let shared = SystemNowPlaying()

    private var inBackground = false
    private var shown = false
    private var listening = false
    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?
    /// The player's own «Сейчас играет» session: without it iOS doesn't take
    /// the app as playing (the AirPlay list said «Нет аудио»).
    private var session: MPNowPlayingSession?
    private var infoCenter: MPNowPlayingInfoCenter { session?.nowPlayingInfoCenter ?? .default() }
    private var commandCenter: MPRemoteCommandCenter { session?.remoteCommandCenter ?? .shared() }

    /// A new player (the next episode opened ahead of time) gets its own
    /// session; the old one takes its card and buttons with it.
    private func follow(_ player: AVPlayer?) {
        guard session?.players.first !== player else { return }
        if listening { listen(false) }
        if shown { hide() }
        session = player.map { p in
            let s = MPNowPlayingSession(players: [p])
            s.automaticallyPublishesNowPlayingInfo = false
            return s
        }
        if session != nil { log("«Сейчас играет»: сессия плеера подключена") }
    }

    func setBackground(_ background: Bool) {
        guard background != inBackground else { return }
        inBackground = background
        refresh()
    }

    /// Called when playback, picture in picture or the app's state changes.
    func refresh() {
        follow(NowPlaying.shared.model?.player)
        // Kodik's web player answers headset buttons itself.
        listen(NowPlaying.shared.model.map { m in
            guard !m.isPrepared else { return false }
            return m.mode == .native ? m.isPlaying || listening : m.mode == .loading && listening
        } ?? false)
        let overPlayer = !inBackground && !PiPManager.shared.isActive && NowPlaying.shared.expanded
            && !AirPlayButton.shared.listOpen && !AirPlayButton.shared.active
        guard !overPlayer, let m = NowPlaying.shared.model, m.mode == .native, !m.isPrepared,
              m.isPlaying || shown else {
            hide()
            return
        }
        show(m)
    }

    private func show(_ m: PlayerModel) {
        if !shown {
            shown = true
            addCommands()
            log("Карточка «Сейчас играет» включена: видео играет")
        }
        session?.becomeActiveIfPossible { active in
            if !active { log("«Сейчас играет»: iOS не сделала сессию активной") }
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: m.episode.label,
            MPMediaItemPropertyArtist: m.anime.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: m.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: m.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        let d = m.duration
        if d > 0 { info[MPMediaItemPropertyPlaybackDuration] = d }
        if let cover = m.anime.cover {
            if cover != artworkURL {
                artworkURL = cover
                artwork = ImageLoader.shared.cached(cover).map(Self.artwork)
                // Not in memory: the card gets it as soon as it is loaded.
                if artwork == nil {
                    Task {
                        guard let img = await ImageLoader.shared.image(cover), artworkURL == cover else { return }
                        artwork = Self.artwork(img)
                        refresh()
                    }
                }
            }
            if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        }
        infoCenter.nowPlayingInfo = info
    }

    private static func artwork(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }

    private func hide() {
        guard shown else { return }
        shown = false
        infoCenter.nowPlayingInfo = nil
        let c = commandCenter
        turnOff([c.skipForwardCommand, c.skipBackwardCommand, c.changePlaybackPositionCommand])
        log("Карточка «Сейчас играет» убрана")
    }

    private func turnOff(_ commands: [MPRemoteCommand]) {
        for cmd in commands {
            cmd.removeTarget(nil)
            cmd.isEnabled = false
        }
    }

    /// Play and pause from AirPods, a headset or a keyboard: from the moment
    /// a video plays until the player is closed, wherever the app is.
    private func listen(_ on: Bool) {
        guard on != listening else { return }
        listening = on
        let c = commandCenter
        let commands: [MPRemoteCommand] = [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand]
        guard on else { return turnOff(commands) }
        for cmd in commands { cmd.isEnabled = true }
        c.playCommand.addTarget { _ in Self.onMain("пуск") { if !$0.playsOrWaits { $0.togglePlay() } } }
        c.pauseCommand.addTarget { _ in Self.onMain("пауза") { $0.pause() } }
        c.togglePlayPauseCommand.addTarget { _ in Self.onMain("пауза/пуск") { $0.togglePlay() } }
        log("Кнопки наушников управляют плеером")
    }

    /// The card's own buttons.
    private func addCommands() {
        let c = commandCenter
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        for cmd in [c.skipForwardCommand, c.skipBackwardCommand, c.changePlaybackPositionCommand] as [MPRemoteCommand] {
            cmd.isEnabled = true
        }
        c.skipForwardCommand.addTarget { _ in Self.onMain("+10 с") { $0.seek($0.currentTime + 10) } }
        c.skipBackwardCommand.addTarget { _ in Self.onMain("−10 с") { $0.seek(max($0.currentTime - 10, 0)) } }
        c.changePlaybackPositionCommand.addTarget { event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            return Self.onMain("перемотка") { $0.seek(t) }
        }
    }

    /// Remote commands may arrive off the main thread; the player is moved
    /// on it, and the card is brought up to date afterwards.
    nonisolated private static func onMain(_ name: String, _ body: @escaping @MainActor (PlayerModel) -> Void) -> MPRemoteCommandHandlerStatus {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let m = NowPlaying.shared.model else { return }
                log("Команда с наушников или карточки: \(name)")
                body(m)
                SystemNowPlaying.shared.refresh()
            }
        }
        return .success
    }
}
