import BackgroundTasks
import UIKit

/// Downloads an iPad goes on with after the app is left. iPadOS shows their
/// progress itself, on the Home and Lock Screen, and lets the app run until
/// they end, so nothing has to be handed to the slower system transfer.
/// iOS 26 and later, asked for as the user starts a download; where it is
/// refused, the app's own Live Activity is shown as before.
@MainActor
final class ContinuedDownload {
    static let shared = ContinuedDownload()

    private var task: BGTask?
    private var asked: String?

    /// The task runs: the app stays awake out of sight.
    var isRunning: Bool { task != nil }

    /// «….downloads.*» from Info.plist: each run needs a name of its own.
    nonisolated static func name(in permitted: [String], run: String) -> String? {
        permitted.first { $0.hasSuffix(".downloads.*") }.map { $0.dropLast() + run }
    }

    func begin(title: String, line: String) {
        guard #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .pad, task == nil, asked == nil,
              UIApplication.shared.applicationState == .active else { return }
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        guard let id = Self.name(in: permitted, run: UUID().uuidString) else { return }
        // On the main queue, as everything here.
        let known = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
            MainActor.assumeIsolated { ContinuedDownload.shared.started(task, id) }
        }
        guard known else { return log("Фоновая загрузка iPad: система не приняла имя задачи") }
        asked = id
        Task.detached {
            do {
                try BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: line))
            } catch {
                await ContinuedDownload.shared.refused(id, error)
            }
        }
    }

    private func refused(_ id: String, _ error: Error) {
        guard asked == id else { return }
        asked = nil
        log("Фоновая загрузка iPad не запустилась: \(error.localizedDescription) (\((error as NSError).code))")
    }

    private func started(_ t: BGTask, _ id: String) {
        guard asked == id, let state = LiveDownloads.shared.current else {
            if asked == id { asked = nil }
            return t.setTaskCompleted(success: true)
        }
        asked = nil
        task = t
        log("Фоновая загрузка iPad запущена: прогресс показывает система")
        t.expirationHandler = {
            DispatchQueue.main.async { MainActor.assumeIsolated { ContinuedDownload.shared.expired(t) } }
        }
        LiveDownloads.shared.replaced()
        show(state)
    }

    /// Stopped by the user or by iPadOS (it doesn't say which): what is
    /// left goes on in the system's transfer, as without the task.
    private func expired(_ t: BGTask) {
        guard task === t else { return }
        task = nil
        log("Фоновая загрузка iPad остановлена системой")
        DownloadManager.shared.lostBackground()
        t.setTaskCompleted(success: false)
    }

    func show(_ state: DownloadActivityAttributes.ContentState) {
        guard #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask else { return }
        if t.title != state.anime || t.subtitle != state.line { t.updateTitle(state.anime, subtitle: state.line) }
        t.progress.totalUnitCount = 10_000
        t.progress.completedUnitCount = Int64(state.finished ? 10_000 : min(state.fraction * 10_000, 9_999))
        guard state.finished else { return }
        task = nil
        log("Фоновая загрузка iPad закончена: \(state.line)")
        t.setTaskCompleted(success: state.done > 0)
    }
}
