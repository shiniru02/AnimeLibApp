import QuartzCore
import UIKit

/// Asks ProMotion screens for 120 Hz while the player moves: iOS lowers the
/// refresh rate when it thinks little is changing, and a running display
/// link that asks for 120 keeps it up for the whole move.
@MainActor
final class FrameRate {
    static let shared = FrameRate()

    private var link: CADisplayLink?
    private var until = Date.distantPast

    /// Keeps the screen at its fastest rate for the next `seconds`.
    func boost(_ seconds: Double = 0.8) {
        until = max(until, Date().addingTimeInterval(seconds))
        guard link == nil else { return }
        let l = CADisplayLink(target: Ticker.shared, selector: #selector(Ticker.tick(_:)))
        let top = Float(UIScreen.main.maximumFramesPerSecond)
        l.preferredFrameRateRange = CAFrameRateRange(minimum: min(80, top), maximum: top, preferred: top)
        l.add(to: .main, forMode: .common)
        link = l
    }

    fileprivate func tick() {
        guard Date() > until else { return }
        link?.invalidate()
        link = nil
    }

    private final class Ticker: NSObject {
        static let shared = Ticker()
        @objc func tick(_ l: CADisplayLink) {
            MainActor.assumeIsolated { FrameRate.shared.tick() }
        }
    }
}
