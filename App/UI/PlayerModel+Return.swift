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

    private var playsKodikStream: Bool {
        mode == .native && offlineItem == nil && current?.isKodik == true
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
        // It played on in the background: nothing to mend.
        guard player.timeControlStatus != .playing, item.status == .readyToPlay else { return }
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
            let links = await Self.kodikLinks(page, true) ?? [:]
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
