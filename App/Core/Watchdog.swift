import Foundation
import UIKit

/// Notices when the app stops responding and writes it to the log with the
/// last steps the player took, so a freeze leaves a trace even if the app
/// has to be closed by hand. Short hitches (a quarter of a second and up)
/// go to the log too, one line at most every few seconds.
final class MainWatchdog: @unchecked Sendable {
    static let shared = MainWatchdog()

    private let lock = NSLock()
    private var lastAnswer = Date()
    private var steps: [String] = []
    private var frozen = false
    private var running = false
    /// When the question now waiting for the main thread was sent.
    private var askedAt: Date?
    private var hitchLoggedAt = Date.distantPast

    /// Remembers a step (kept in memory; written out only on a freeze).
    func mark(_ step: String) {
        let f = DateFormatter.watchdog.string(from: Date())
        lock.lock()
        steps.append("\(f) \(step)")
        if steps.count > 12 { steps.removeFirst(steps.count - 12) }
        lock.unlock()
    }

    func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "watchdog"
        thread.qualityOfService = .utility
        thread.start()
    }

    private func loop() {
        while true {
            // A new question only once the last one was answered: a hung
            // main thread doesn't pile them up.
            lock.lock()
            let ask = askedAt == nil
            if ask { askedAt = Date() }
            lock.unlock()
            if ask { DispatchQueue.main.async { [weak self] in self?.answered() } }
            let before = Date()
            Thread.sleep(forTimeInterval: 0.2)
            let slept = Date().timeIntervalSince(before)
            lock.lock()
            let gap = Date().timeIntervalSince(lastAnswer)
            let wasFrozen = frozen
            let recent = steps
            let look = wasFrozen ? .fine : Self.look(gap: gap, slept: slept)
            switch look {
            case .fine: break
            case .paused: lastAnswer = Date()
            case .frozen: frozen = true
            }
            lock.unlock()
            if look == .frozen {
                log("ЗАВИСАНИЕ: приложение не отвечает уже \(Int(gap)) с. Последние шаги: " + recent.joined(separator: " → "))
            }
        }
    }

    enum Look { case fine, paused, frozen }

    /// This thread wakes five times a second. When it slept far longer
    /// itself, iOS had paused the whole app (in the background): the screen
    /// didn't hang.
    static func look(gap: Double, slept: Double) -> Look {
        if slept > 1 { return .paused }
        return gap > 3 ? .frozen : .fine
    }

    private func answered() {
        let now = Date()
        lock.lock()
        let gap = now.timeIntervalSince(lastAnswer)
        let wait = askedAt.map { now.timeIntervalSince($0) } ?? 0
        let wasFrozen = frozen
        lastAnswer = now
        askedAt = nil
        frozen = false
        let quiet = now.timeIntervalSince(hitchLoggedAt) > 5
        let hitch = !wasFrozen && wait >= 0.25 && wait < 3 && quiet
        if hitch { hitchLoggedAt = now }
        lock.unlock()
        if wasFrozen { log("Приложение снова отвечает (стояло около \(Int(gap)) с)") }
        // Only on screen: coming back from the background is no hitch.
        if hitch, UIApplication.shared.applicationState == .active {
            log("Подтормаживание: экран не отвечал \(String(format: "%.2f", wait)) с")
        }
    }
}

private extension DateFormatter {
    static let watchdog: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

/// A step of the player, for the freeze report.
func trace(_ step: String) {
    MainWatchdog.shared.mark(step)
}

/// Waits for `operation` at most `seconds`; nil when time ran out. The
/// operation is told to stop then, and the caller carries on without it,
/// even if it goes on: waiting for another task can't be stopped, and a
/// task group would stay until it ends.
func withTimeout<T: Sendable>(_ seconds: Double, _ operation: @escaping @Sendable () async -> T) async -> T? {
    let work = Task { await operation() }
    let first = FirstAnswer<T>()
    let limit = Task {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        guard !Task.isCancelled else { return }
        first.give(nil)
        work.cancel()
    }
    Task {
        first.give(await work.value)
        limit.cancel()
    }
    return await withTaskCancellationHandler { await first.value() } onCancel: { work.cancel() }
}

/// Hands over the first answer given; the later ones are dropped.
private final class FirstAnswer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: T??
    private var waiter: CheckedContinuation<T?, Never>?

    func give(_ value: T?) {
        lock.lock()
        guard answer == nil else { lock.unlock(); return }
        answer = .some(value)
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.resume(returning: value)
    }

    func value() async -> T? {
        await withCheckedContinuation { c in
            lock.lock()
            if let answer {
                lock.unlock()
                c.resume(returning: answer)
            } else {
                waiter = c
                lock.unlock()
            }
        }
    }
}
