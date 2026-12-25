import AVFoundation
import Foundation
import UIKit

/// Back in the app after a while, or a video cut off: Kodik's links live a
/// few hours only, and iOS drops requests of an app it has put to sleep.
extension PlayerModel {
    /// Where the video stands, or is about to start.
    var spotNow: Double {
        if let pendingSeek { return pendingSeek }
        let t = currentTime
        return t > 0 ? t : position
    }

    static var isAway: Bool { UIApplication.shared.applicationState == .background }

    nonisolated static func isCancelled(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    var playsKodikStream: Bool {
        mode == .native && offlineItem == nil && current?.isKodik == true
    }

    /// Straight from Kodik's server, not through the cache or from the phone:
    /// there silence and old links are seen to by the player itself.
    var playsKodikDirect: Bool {
        playsKodikStream && !StreamCache.isStream(player.currentItem?.asset) && candidates[safe: candidateIndex]?.isFileURL != true
    }

    /// The app is on screen again: what was cut off meanwhile goes on.
    func returnedToApp() {
        if cutOff {
            cutOff = false
            log("Возврат в приложение: открытие серии \(episode.number) оборвалось, открываю снова")
            let spot = cutOffSpot
            Task {
                if let t = current, !translations.isEmpty { await play(t, at: spot) } else { await load(episode, resume: true) }
            }
            return
        }
        guard playsKodikStream, !refreshingLink, let url = candidates[safe: candidateIndex] ?? candidates.first else { return }
        guard let item = player.currentItem, item.status != .failed else {
            renewKodikLink("видео оборвалось, пока приложение было свёрнуто", paused: pausedByHand)
            return
        }
        // It played on in the background: nothing to mend. The cache asks
        // for a new link itself.
        guard playsKodikDirect, player.timeControlStatus != .playing, item.status == .readyToPlay else { return }
        let token = loadToken
        Task {
            guard await Self.linkIsDead(url), token == loadToken, item === player.currentItem else { return }
            renewKodikLink("ссылка устарела, пока приложение было свёрнуто", paused: pausedByHand)
        }
    }

    /// Kodik refuses a link that is out of date; no connection says nothing.
    nonisolated static func linkIsDead(_ url: URL) async -> Bool {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        for (k, v) in await VideoWarmup.headers { req.setValue(v, forHTTPHeaderField: k) }
        guard let (_, r) = try? await URLSession.shared.data(for: req), let status = (r as? HTTPURLResponse)?.statusCode else { return false }
        log("Kodik: ссылка на видео после возврата — \(status < 400 ? "рабочая" : "не работает (HTTP \(status))")")
        return status >= 400
    }

    /// Seconds to hold ahead once the video runs. Kodik's comes straight from
    /// its server, which goes silent for half a minute at times.
    var bufferAhead: Double { playsKodikDirect ? Self.kodikAhead : 30 }
    static let kodikAhead: Double = 120

    /// Up to where the video is loaded from the spot it stands at.
    static func loadedEnd(_ item: AVPlayerItem) -> Double {
        let now = item.currentTime().seconds
        return item.loadedTimeRanges.map(\.timeRangeValue)
            .first { $0.end.seconds > now - 1 && $0.start.seconds <= now + 3 }?.end.seconds ?? 0
    }

    /// Nothing has come for a while with little left ahead: the server went silent.
    nonisolated static func wentSilent(still: Double, ahead: Double, left: Double) -> Bool {
        still >= 6 && ahead < 30 && left > ahead + 2
    }

    /// While the video still plays on what is loaded, new links are asked
    /// for: if it does run out, it goes on from them at once.
    func watchData() {
        guard autoplay, playsKodikDirect, let item = player.currentItem, item.status == .readyToPlay else { return }
        let end = Self.loadedEnd(item)
        if seeking || abs(end - loadedEnd) > 0.1 {
            loadedEnd = end
            grewAt = Date()
            return
        }
        let still = Date().timeIntervalSince(grewAt)
        guard Self.wentSilent(still: still, ahead: VideoWarmup.buffered(item), left: duration - currentTime),
              !refreshingLink, Date().timeIntervalSince(spareAskedAt) > 60,
              let t = current, let page = t.src.flatMap({ URL.lib($0) }) else { return }
        spareAskedAt = Date()
        log("Kodik: \(Int(still)) с нет новых данных (\(bufferState())), готовлю новую ссылку заранее")
        let id = episode.id
        Task {
            guard let links = await Self.kodikLinks(page, true), !links.isEmpty,
                  current == t, episode.id == id else { return }
            spareLinks = (id, t, links, Date())
            if let url = quality.flatMap({ links[$0] }) { VideoWarmup.shared.open(url) }
        }
    }

    /// The links asked for ahead, once.
    private func takeSpareLinks(_ t: Translation) -> [Int: URL]? {
        defer { spareLinks = nil }
        guard let s = spareLinks, s.episode == episode.id, s.translation == t, Date().timeIntervalSince(s.at) < 300 else { return nil }
        return s.links
    }

    /// Twice a minute at most: a link that fails at once isn't asked for forever.
    var mayRenewLink: Bool {
        linkRenewals = linkRenewals.filter { Date().timeIntervalSince($0) < 60 }
        return playsKodikStream && !refreshingLink && linkRenewals.count < 2
    }

    /// Asks Kodik for new links and goes on from the same spot.
    func renewKodikLink(_ why: String, paused: Bool) {
        guard mayRenewLink, let t = current, let src = t.src, let page = URL.lib(src) else { return }
        linkRenewals.append(Date())
        refreshingLink = true
        let token = loadToken
        let spot = spotNow
        log("Kodik: \(why) — беру новую ссылку, продолжу с \(Timecode.display(spot))\(paused ? " (на паузе)" : "")")
        Task {
            let links: [Int: URL]
            if let spare = takeSpareLinks(t) { links = spare } else { links = await Self.kodikLinks(page, true) ?? [:] }
            refreshingLink = false
            guard token == loadToken, current == t, mode == .native else { return }
            guard let q = quality.flatMap({ links[$0] == nil ? nil : $0 }) ?? links.keys.max(), let url = links[q] else {
                if Self.isAway || !SiteSync.shared.online {
                    log("Kodik: новой ссылки пока нет, попробую при возврате в приложение")
                    cutOff = true
                    cutOffSpot = spot
                    return
                }
                // The old one a few times more, then Kodik's web player.
                log("Kodik: новую ссылку не дали")
                pendingSeek = spot
                openPaused = paused
                networkFailed = true
                candidateIndex = candidates.count
                startCandidate()
                return
            }
            log("Kodik: новая ссылка получена (\(q)p)")
            kodikQualities = links.keys.sorted(by: >)
            quality = q
            candidates = [url]
            candidateIndex = 0
            networkFailed = false
            pendingSeek = spot
            settledAt = nil
            openedAt = Date()
            openPaused = paused
            startCandidate()
        }
    }
}
