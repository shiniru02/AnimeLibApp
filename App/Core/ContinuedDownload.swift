import BackgroundTasks
import UIKit

/// Downloads an iPad goes on with after the app is left, and an iPhone whose
/// island can't be drawn by the app's widget. The system shows their progress
/// itself, on the Home and Lock Screen, and lets the app run until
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

    private static var isUsed: Bool {
        UIDevice.current.userInterfaceIdiom == .pad || WidgetCheck.problem != nil
    }

    /// «….downloads.*» from Info.plist: each run needs a name of its own.
    /// iOS takes only one that begins with the app's id, which signing can change.
    nonisolated static func name(in permitted: [String], app: String, run: String) -> String? {
        permitted.first { $0 == app + ".downloads.*" }.map { $0.dropLast() + run }
    }

    func begin(title: String, line: String) {
        guard #available(iOS 26.0, *), Self.isUsed, task == nil, asked == nil,
              UIApplication.shared.applicationState == .active else { return }
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        let app = Bundle.main.bundleIdentifier ?? ""
        guard let id = Self.name(in: permitted, app: app, run: UUID().uuidString) else {
            return log("Фоновая загрузка не запустилась: приложение подписано как \(app)")
        }
        // On the main queue, as everything here.
        let known = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
            MainActor.assumeIsolated { ContinuedDownload.shared.started(task, id) }
        }
        guard known else { return log("Фоновая загрузка: система не приняла имя задачи") }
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
        log("Фоновая загрузка не запустилась: \(error.localizedDescription) (\((error as NSError).code))")
    }

    private func started(_ t: BGTask, _ id: String) {
        guard asked == id, let state = LiveDownloads.shared.current else {
            if asked == id { asked = nil }
            return t.setTaskCompleted(success: true)
        }
        asked = nil
        task = t
        log("Фоновая загрузка запущена: прогресс показывает система")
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
        log("Фоновая загрузка остановлена системой")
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
        log("Фоновая загрузка закончена: \(state.line)")
        t.setTaskCompleted(success: state.done > 0)
    }
}
