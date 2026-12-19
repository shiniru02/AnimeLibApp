import Foundation
import Observation
import UIKit

/// One episode saved for watching without the internet.
struct DownloadItem: Codable, Identifiable, Hashable {
    enum State: String, Codable { case waiting, downloading, failed, done }

    /// The episode's id: one file per episode.
    let id: Int
    let anime: Anime
    let animeId: Int?
    let episode: Episode
    let translation: Translation
    let quality: Int
    var state: State
    var received: Int64 = 0
    var total: Int64 = 0
    /// File names inside the downloads folder (the folder's own path
    /// changes when the app is installed again).
    var file: String?
    var subtitleFile: String?
    var subtitleFormat: String?
    var error: String?
    var urls: [URL]
    var urlIndex = 0
    let added: Date

    var fraction: Double { total > 0 ? min(Double(received) / Double(total), 1) : 0 }
    var isActive: Bool { state == .waiting || state == .downloading }
}

/// A title's episode list, kept so downloaded episodes open in order offline.
struct DownloadTitle: Codable {
    let anime: Anime
    var animeId: Int?
    var episodes: [Episode]
}

/// Downloads episodes with the system's background transfer: the file keeps
/// coming while the app is in the background or even suspended, because iOS
/// moves it in a process of its own. iOS stops it only when the app is
/// swiped away in the app switcher; the app picks it up again on next launch.
@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    private(set) var items: [Int: DownloadItem] = [:]
    private(set) var titles: [String: DownloadTitle] = [:]

    @ObservationIgnored private var tasks: [Int: URLSessionDownloadTask] = [:]
    /// Kodik episodes a new address is being asked for, and when each was
    /// last given one: a file refused right after that has failed.
    @ObservationIgnored private var renewing: Set<Int> = []
    @ObservationIgnored private var renewedAt: [Int: Date] = [:]
    /// Given by iOS when it woke the app for finished downloads; called once
    /// everything is saved, so iOS can put the app back to sleep.
    @ObservationIgnored var backgroundCompletion: (() -> Void)?
    private let delegate = DownloadDelegate()
    @ObservationIgnored private var session: URLSession!

    /// Episodes downloaded at the same time; the rest wait in a queue. The
    /// server's limit on connections isn't enough: over HTTP/2 every
    /// transfer shares one connection.
    static let atOnce = 2

    static var sessionId: String { (Bundle.main.bundleIdentifier ?? "animelib") + ".downloads" }

    private init() {
        load()
        let cfg = URLSessionConfiguration.background(withIdentifier: Self.sessionId)
        cfg.sessionSendsLaunchEvents = true
        cfg.isDiscretionary = false
        cfg.httpMaximumConnectionsPerHost = Self.atOnce
        session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        // After this object exists: the check reaches DownloadManager.shared.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { DownloadManager.shared.reconcile() }
        }
    }

    // MARK: Questions

    func item(_ episodeId: Int) -> DownloadItem? { items[episodeId] }

    /// A finished download whose file is still there.
    func local(_ episodeId: Int) -> DownloadItem? {
        guard let i = items[episodeId], i.state == .done, let f = i.file else { return nil }
        return FileManager.default.fileExists(atPath: Self.folder().appendingPathComponent(f).path) ? i : nil
    }

    func fileURL(_ item: DownloadItem) -> URL? {
        item.file.map { Self.folder().appendingPathComponent($0) }
    }

    func subtitleURL(_ item: DownloadItem) -> URL? {
        item.subtitleFile.map { Self.folder().appendingPathComponent($0) }
    }

    var active: [DownloadItem] { items.values.filter(\.isActive) }

    var bytesOnDisk: Int64 {
        items.values.filter { $0.state == .done }.reduce(0) { $0 + $1.total }
    }

    // MARK: Actions

    /// Starts downloading an episode in the given dub and quality.
    func start(anime: Anime, animeId: Int?, episodes: [Episode], episode: Episode,
               translation t: Translation, quality: Int) async {
        guard items[episode.id]?.isActive != true, let source = await Self.source(t, quality: quality),
              items[episode.id]?.isActive != true else { return }
        removeFiles(episode.id)
        var title = titles[anime.slug] ?? DownloadTitle(anime: anime, animeId: animeId, episodes: episodes)
        if !episodes.isEmpty { title.episodes = episodes }
        if title.animeId == nil { title.animeId = animeId }
        titles[anime.slug] = title
        items[episode.id] = DownloadItem(id: episode.id, anime: anime, animeId: animeId, episode: episode,
                                         translation: t, quality: source.quality, state: .waiting,
                                         urls: source.urls, added: Date())
        log("Скачивание: \(anime.title), \(episode.label), \(t.team), \(source.quality)p\(t.isKodik ? ", Kodik" : "")")
        if source.urls.isEmpty { noFile(episode.id) }
        LiveDownloads.shared.prepareCover(anime)
        save()
        pump()
        if !t.subtitles.isEmpty { Task { await fetchSubtitles(episode.id, t) } }
    }

    /// Where a dub's file is, in this quality or the nearest to it: on
    /// AnimeLib's servers, or the file Kodik gives. No addresses: Kodik
    /// didn't give them now.
    static func source(_ t: Translation, quality: Int, fresh: Bool = false) async -> (quality: Int, urls: [URL])? {
        if t.isNative {
            guard let q = t.qualities.first(where: { $0.quality == quality }) ?? t.pick(quality) else { return nil }
            let urls = await VideoWarmup.shared.fastestFirst(await API.shared.videoURLs(t, q))
            return urls.isEmpty ? nil : (q.quality, urls)
        }
        guard t.isKodik, let page = t.src.flatMap({ URL.lib($0) }) else { return nil }
        let files = (await PlayerModel.kodikLinks(page, fresh) ?? [:]).compactMapValues(KodikStream.file)
        let have = files.keys.sorted(by: >)
        let limit = quality == 0 ? Int.max : quality
        guard let q = have.first(where: { $0 <= limit }) ?? have.last, let url = files[q] else { return (quality, []) }
        return (q, [url])
    }

    /// The dub for one of several episodes: the one picked, AnimeLib's
    /// player before Kodik, else the one this title is watched in.
    static func dub(_ list: [Translation], teamId: Int?, slug: String) -> Translation? {
        let sorted = TranslationPicker.sorted(list)
        return teamId.flatMap { id in sorted.first { $0.teamId == id } } ?? TranslationPicker.choose(sorted, slug: slug)
    }

    /// Several episodes at once, one after another: each in the dub picked
    /// (or the one chosen for the title) and the nearest quality to `quality`.
    func startMany(anime: Anime, animeId: Int?, episodes all: [Episode], picks: [Episode],
                   teamId: Int?, quality: Int) async {
        log("Скачивание нескольких серий: \(anime.title), \(picks.count) шт.")
        for ep in picks {
            if let i = items[ep.id], i.isActive || i.state == .done { continue }
            guard let info = try? await SitePriority.background({ try await API.shared.episode(ep.id) }) else {
                log("Серия \(ep.number): не удалось узнать озвучки, пропускаю")
                continue
            }
            guard let t = Self.dub(info.translations, teamId: teamId, slug: anime.slug) else {
                log("Серия \(ep.number): нет озвучки, пропускаю")
                continue
            }
            await start(anime: anime, animeId: animeId ?? info.animeId, episodes: all, episode: ep,
                        translation: t, quality: quality)
        }
    }

    func cancel(_ id: Int) {
        tasks[id]?.cancel()
        tasks[id] = nil
        remove(id)
        // A transfer the app lost track of (made before a restart, or a
        // second try on another server) is found by its label and stopped too.
        let label = String(id)
        session.getAllTasks { all in
            for t in all where t.taskDescription == label { t.cancel() }
        }
        log("Скачивание серии id \(id) отменено")
        pump()
    }

    func delete(_ id: Int) {
        tasks[id]?.cancel()
        tasks[id] = nil
        remove(id)
        pump()
    }

    /// «Удалять просмотренные»: a watched episode's file goes; while it
    /// plays, only once the player moves on (see removeWatched).
    func watched(_ id: Int) {
        guard Prefs.deleteWatchedDownloads, let i = items[id], i.state == .done,
              NowPlaying.shared.model?.episode.id != id else { return }
        log("Серия \(i.episode.number) «\(i.anime.title)» просмотрена — удаляю скачанный файл")
        delete(id)
    }

    /// Every watched download, when the setting is on.
    func removeWatched() {
        guard Prefs.deleteWatchedDownloads else { return }
        for id in Array(items.keys) where Store.shared.progress[id]?.watched == true { watched(id) }
    }

    func deleteAll() {
        for id in Array(items.keys) { delete(id) }
        titles.removeAll()
        save()
    }

    func deleteTitle(_ slug: String) {
        for i in items.values where i.anime.slug == slug { delete(i.id) }
    }

    func retry(_ id: Int) {
        guard var i = items[id], i.state == .failed else { return }
        i.error = nil
        // Kodik's address lives a few hours: a new one for every try.
        if i.translation.isKodik {
            items[id] = i
            renew(id)
            return
        }
        i.state = .waiting
        items[id] = i
        save()
        pump()
    }

    /// Asks Kodik for the file's address again and downloads from it.
    private func renew(_ id: Int) {
        guard var i = items[id], !renewing.contains(id) else { return }
        renewing.insert(id)
        // Waiting, but not for its turn: pump leaves it alone.
        i.state = .waiting
        items[id] = i
        log("Скачивание серии \(i.episode.number): прошу у Kodik новую ссылку")
        Task {
            let source = await Self.source(i.translation, quality: i.quality, fresh: true)
            renewing.remove(id)
            guard var now = items[id], now.isActive else { return }
            now.urls = source?.urls ?? []
            now.urlIndex = 0
            now.received = 0
            items[id] = now
            try? FileManager.default.removeItem(at: Self.folder().appendingPathComponent("\(id).resume"))
            if now.urls.isEmpty { noFile(id) } else { save() }
            pump()
        }
    }

    private func noFile(_ id: Int) {
        guard var i = items[id] else { return }
        log("Скачивание серии \(i.episode.number): Kodik не дал файл")
        i.state = .failed
        i.error = "Kodik не дал файл, попробуйте ещё раз"
        items[id] = i
        save()
    }

    // MARK: Transfers

    /// Starts queued episodes, oldest first, while fewer than `atOnce` run.
    /// Ones that were already loading (before a restart) go first.
    private func pump() {
        let queued = items.values
            .filter { $0.isActive && tasks[$0.id] == nil && !renewing.contains($0.id) }
            .sorted { ($0.state == .downloading ? 0 : 1, $0.added) < ($1.state == .downloading ? 0 : 1, $1.added) }
        for i in queued where tasks.count < Self.atOnce {
            begin(i.id)
        }
        LiveDownloads.shared.refresh(force: true)
    }

    private func begin(_ id: Int) {
        guard var i = items[id], i.urlIndex < i.urls.count else { return }
        let task: URLSessionDownloadTask
        let resume = Self.folder().appendingPathComponent("\(id).resume")
        if let data = try? Data(contentsOf: resume) {
            try? FileManager.default.removeItem(at: resume)
            task = session.downloadTask(withResumeData: data)
            log("Скачивание серии id \(id): продолжаю с \(ByteCountFormatter.string(fromByteCount: i.received, countStyle: .file))")
        } else {
            var req = URLRequest(url: i.urls[i.urlIndex])
            for (k, v) in VideoWarmup.headers { req.setValue(v, forHTTPHeaderField: k) }
            task = session.downloadTask(with: req)
        }
        task.taskDescription = String(id)
        tasks[id] = task
        i.state = .downloading
        items[id] = i
        save()
        task.resume()
        LiveDownloads.shared.refresh(force: true)
    }

    private func fetchSubtitles(_ id: Int, _ t: Translation) async {
        let sub = t.subtitles.first { $0.format == "vtt" } ?? t.subtitles.first { $0.format == "ass" } ?? t.subtitles.first
        guard let sub, let url = URL.lib(sub.src) else { return }
        var req = URLRequest(url: url, timeoutInterval: 20)
        for (k, v) in VideoWarmup.headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let name = "\(id).\(sub.format)"
            try data.write(to: Self.folder().appendingPathComponent(name))
            guard var i = items[id] else { return }
            i.subtitleFile = name
            i.subtitleFormat = sub.format
            items[id] = i
            save()
        } catch {
            log("Субтитры для скачанной серии не загрузились: \(error.localizedDescription)")
        }
    }

    /// iOS keeps transfers across launches; the list is matched with them.
    /// Ones iOS dropped (the app was swiped away) start again, from where
    /// they stopped when iOS left the part already loaded.
    private func reconcile() {
        for (id, i) in items where i.state == .done && local(id) == nil {
            log("Скачанный файл серии id \(id) пропал, убираю из списка")
            remove(id)
        }
        session.getAllTasks { all in
            let pairs: [(Int, URLSessionDownloadTask)] = all.compactMap { t in
                guard let d = t as? URLSessionDownloadTask, let id = Int(t.taskDescription ?? "") else { return nil }
                return (id, d)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { DownloadManager.shared.attach(pairs) }
            }
        }
    }

    private func attach(_ pairs: [(Int, URLSessionDownloadTask)]) {
        for (id, task) in pairs {
            if items[id]?.isActive == true { tasks[id] = task } else { task.cancel() }
        }
        let lost = items.values.filter { $0.state == .downloading && tasks[$0.id] == nil }
        for i in lost {
            log("Скачивание серии \(i.episode.number) «\(i.anime.title)» прервалось, запускаю снова")
        }
        pump()
    }

    // MARK: Events from the transfer (main thread)

    fileprivate func progress(_ id: Int, written: Int64, expected: Int64) {
        guard var i = items[id], i.isActive else { return }
        i.state = .downloading
        i.received = written
        if expected > 0 { i.total = expected }
        items[id] = i
        LiveDownloads.shared.refresh(force: false)
    }

    fileprivate func saved(_ id: Int, file: String, bytes: Int64) {
        guard var i = items[id] else {
            try? FileManager.default.removeItem(at: Self.folder().appendingPathComponent(file))
            return
        }
        i.state = .done
        i.file = file
        i.total = bytes
        i.received = bytes
        i.error = nil
        items[id] = i
        tasks[id] = nil
        save()
        log("Скачано: \(i.anime.title), \(i.episode.label), \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
        pump()
    }

    /// The server answered with something that isn't the video.
    fileprivate func badAnswer(_ id: Int, status: Int) {
        tasks[id] = nil
        guard var i = items[id] else { return }
        log("Скачивание серии id \(id): сервер \(i.urls[safe: i.urlIndex]?.host ?? "?") ответил \(status)")
        if i.translation.isKodik, renewedAt[id].map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            renewedAt[id] = Date()
            renew(id)
            pump()
            return
        }
        VideoWarmup.shared.forget(i.urls[safe: i.urlIndex]?.host)
        if i.urlIndex + 1 < i.urls.count {
            i.urlIndex += 1
            i.received = 0
            items[id] = i
            begin(id)
        } else {
            i.state = .failed
            i.error = "Сервер не отдал видео (HTTP \(status))"
            items[id] = i
            save()
            pump()
        }
    }

    fileprivate func failed(_ id: Int, task: Int?, error: Error, resumeData: Data?) {
        // A transfer that was already replaced by a new one.
        if let task, let current = tasks[id], current.taskIdentifier != task { return }
        tasks[id] = nil
        guard var i = items[id], i.isActive else { return }
        let e = error as NSError
        let reason = e.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] as? Int
        if e.domain == NSURLErrorDomain, e.code == NSURLErrorCancelled, resumeData == nil, reason == nil { return }
        if let resumeData {
            try? resumeData.write(to: Self.folder().appendingPathComponent("\(id).resume"))
        }
        // Swiped away in the app switcher: iOS stopped it; it goes on now.
        if reason == NSURLErrorCancelledReasonUserForceQuitApplication {
            log("Скачивание серии \(i.episode.number) остановилось, когда приложение закрыли из переключателя; продолжаю")
            begin(id)
            return
        }
        log("Скачивание серии \(i.episode.number) «\(i.anime.title)» прервалось: \(error.localizedDescription)")
        i.state = .failed
        i.error = error.localizedDescription
        items[id] = i
        save()
        pump()
    }

    fileprivate func finishedEvents() {
        LiveDownloads.shared.refresh(force: true)
        guard let done = backgroundCompletion else { return }
        backgroundCompletion = nil
        Task {
            await LiveDownloads.shared.flush()
            done()
        }
    }

    // MARK: Storage

    private func remove(_ id: Int) {
        removeFiles(id)
        let slug = items[id]?.anime.slug
        items[id] = nil
        if let slug, !items.values.contains(where: { $0.anime.slug == slug }) { titles[slug] = nil }
        save()
        LiveDownloads.shared.refresh(force: true)
    }

    private func removeFiles(_ id: Int) {
        let fm = FileManager.default
        let dir = Self.folder()
        if let names = try? fm.contentsOfDirectory(atPath: dir.path) {
            for n in names where n.hasPrefix("\(id).") { try? fm.removeItem(at: dir.appendingPathComponent(n)) }
        }
    }

    /// Application Support/Downloads, left out of iCloud backups.
    nonisolated static func folder() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("Downloads", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    private static var listURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("downloads.json")
    }

    private struct Saved: Codable {
        var items: [DownloadItem]
        var titles: [DownloadTitle]
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.listURL),
              let s = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        items = Dictionary(s.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        titles = Dictionary(s.titles.map { ($0.anime.slug, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func save() {
        let s = Saved(items: Array(items.values), titles: Array(titles.values))
        guard let data = try? JSONEncoder().encode(s) else { return }
        _ = Self.folder()
        try? data.write(to: Self.listURL, options: .atomic)
    }
}

/// Receives the transfer's events on its own thread and passes them to the
/// main thread. The finished file is moved right here, before returning, as
/// iOS deletes it afterwards.
final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var lastProgress: [Int: Date] = [:]

    private func main(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = Int(downloadTask.taskDescription ?? "") else { return }
        lock.lock()
        let last = lastProgress[id] ?? .distantPast
        let due = Date().timeIntervalSince(last) > 0.5
        if due { lastProgress[id] = Date() }
        lock.unlock()
        guard due else { return }
        main { DownloadManager.shared.progress(id, written: totalBytesWritten, expected: totalBytesExpectedToWrite) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = Int(downloadTask.taskDescription ?? "") else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let fm = FileManager.default
        let bytes = ((try? fm.attributesOfItem(atPath: location.path))?[.size] as? NSNumber)?.int64Value ?? 0
        // An error page instead of the video: a few kilobytes of text.
        guard (200...299).contains(status), bytes > 1_000_000 else {
            main { DownloadManager.shared.badAnswer(id, status: status == 200 ? 204 : status) }
            return
        }
        let name = "\(id).mp4"
        let dest = DownloadManager.folder().appendingPathComponent(name)
        do {
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: location, to: dest)
            main { DownloadManager.shared.saved(id, file: name, bytes: bytes) }
        } catch {
            main { DownloadManager.shared.failed(id, task: nil, error: error, resumeData: nil) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = Int(task.taskDescription ?? "") else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let taskId = task.taskIdentifier
        main { DownloadManager.shared.failed(id, task: taskId, error: error, resumeData: resume) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        main { DownloadManager.shared.finishedEvents() }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Wakes the download list at launch and takes iOS's call when downloads
/// finished while the app was not running.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = DownloadManager.shared
        LiveDownloads.shared.watchBackground()
        return true
    }

    /// Full screen from the player's button holds the screen sideways (and
    /// leaving it holds it upright) until the phone itself is turned that way.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { ScreenTurn.mask }
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        log("iOS разбудил приложение: скачивания закончились")
        DownloadManager.shared.backgroundCompletion = completionHandler
    }
}
