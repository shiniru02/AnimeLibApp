import Foundation
import Observation
import UIKit

/// Where a title stopped, as the devices tell each other.
struct TitleSpot: Codable, Equatable, Sendable {
    var slug: String
    var title: String = ""
    var cover: String?
    var episodeId: Int = 0
    var episodeLabel: String = ""
    var position: Double = 0
    var duration: Double = 0
    var endingStart: Double?
    var seen: Bool?
    var updated: Date
    /// The device that was watching.
    var device: String?
    /// Taken out of the history: without this it would come back from
    /// another device's file.
    var removed: Bool?
    /// When the title was taken out of «Продолжить просмотр»; it is back
    /// once something of it is watched after that.
    var hidden: Date?
}

/// Which episodes are marked watched and which were unmarked by hand, each
/// with when (seconds since 1970; 0: before 2.49, the time isn't known).
struct EpisodeMarks: Codable, Equatable, Sendable {
    var watched: [Int: Double] = [:]
    var unwatched: [Int: Double] = [:]
}

/// One device's file in the shared folder. Each device writes only its own
/// and reads all, so two devices never overwrite each other.
struct ProgressFile: Codable, Sendable {
    var version = 1
    var device: String
    var titles: [TitleSpot]
    /// nil: written by a version before 2.49.
    var marks: EpisodeMarks? = nil
    /// Settings, dubs and found skips; nil: a version before 2.50.
    var items: [String: SyncItem]? = nil

    /// The titles to compare spots by: where the marks come on their own,
    /// with their times, the spot's copy of one is left out.
    var spots: [TitleSpot] {
        guard marks != nil else { return titles }
        return titles.map { var s = $0; s.seen = nil; return s }
    }

    static func encode(_ file: ProgressFile) throws -> Data {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(file)
    }

    static func decode(_ data: Data) throws -> ProgressFile {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try dec.decode(ProgressFile.self, from: data)
    }
}

enum SpotMerge {
    /// The spots from other devices that are fresher than the ones here: per
    /// title the latest wins, the rest stays as it is.
    static func fresher(than local: [TitleSpot], in files: [ProgressFile]) -> [TitleSpot] {
        var best: [String: Date] = [:]
        for s in local { best[s.slug] = max(best[s.slug] ?? .distantPast, s.updated) }
        var won: [String: TitleSpot] = [:]
        for s in files.flatMap(\.spots) {
            // A rounding of the time is not a fresher spot.
            if let b = best[s.slug], s.updated.timeIntervalSince(b) < 0.01 { continue }
            best[s.slug] = s.updated
            won[s.slug] = s
        }
        return won.values.sorted { $0.updated > $1.updated }
    }

    /// The latest mark of every episode among the other devices.
    static func marks(in files: [ProgressFile]) -> [Int: (watched: Bool, at: Double)] {
        var best: [Int: (watched: Bool, at: Double)] = [:]
        for m in files.compactMap(\.marks) {
            for (id, at) in m.unwatched where at > best[id]?.at ?? -1 { best[id] = (false, at) }
            for (id, at) in m.watched where at >= best[id]?.at ?? -1 { best[id] = (true, at) }
        }
        return best
    }

    /// Whether another device's mark replaces the one here: the later one
    /// does. One with no time only fills in an episode with no mark at all.
    static func wins(_ m: (watched: Bool, at: Double), over mine: Bool?, at: Double?, cleared: Double = 0) -> Bool {
        if cleared > 0, m.at <= cleared { return false }
        if m.at <= 0 { return m.watched && mine == nil }
        return mine == nil || m.at > (at ?? 0) + 0.01
    }

    /// When each title was last taken out of «Продолжить просмотр», here or
    /// on another device.
    static func hidden(_ local: [String: Date], in files: [ProgressFile]) -> [String: Date] {
        files.flatMap(\.titles).reduce(into: local) { all, s in
            guard let at = s.hidden else { return }
            all[s.slug] = max(all[s.slug] ?? .distantPast, at)
        }
    }
}

/// Carries «where I stopped» between the user's devices through the shared
/// folder: written as it is watched, read when the app opens or comes back
/// and before a title is opened.
@MainActor
@Observable
final class ProgressSync {
    static let shared = ProgressSync()

    nonisolated static let folder = "Progress"
    /// The last time the folder was read or written.
    private(set) var lastExchange: Date?

    @ObservationIgnored private var written: Int?
    @ObservationIgnored private var sentToDrive: Int?
    @ObservationIgnored private var pulling: Task<Void, Never>?
    @ObservationIgnored private var pulledAt = Date.distantPast
    @ObservationIgnored private let reading = DispatchQueue(label: "progress.read", qos: .userInitiated)
    @ObservationIgnored private let writing = DispatchQueue(label: "progress.write", qos: .utility)

    /// This installation; a new phone made from a copy gets its own.
    static var device: String? { UIDevice.current.identifierForVendor.map { String($0.uuidString.prefix(8)) } }

    /// Writes this device's file, if anything changed since the last time.
    /// `now`: it goes to Google at once even while an episode plays.
    func push(now: Bool = false) {
        guard SharedFolder.syncs, SharedFolder.mayBeShared, let device = Self.device else { return }
        SyncItems.shared.note()
        let revision = Store.shared.spotsRevision + SyncItems.shared.revision
        guard written != revision else {
            sendToDrive(device, now: now)
            return
        }
        written = revision
        let file = ProgressFile(device: device, titles: Store.shared.spots(), marks: Store.shared.marks(),
                                items: SyncItems.shared.ledger)
        // Leaving the app: the system gives a moment to finish writing.
        let task = UIApplication.shared.beginBackgroundTask(withName: "progress")
        Task {
            do {
                let done: Bool? = try await writing.run {
                    let data = try ProgressFile.encode(file)
                    return try SharedFolder.withRoot { root in
                        try SharedFolder.write(data, to: Self.file(device, in: root))
                        return true
                    }
                }
                if done == nil {
                    written = nil
                    if SharedFolder.isPicked { throw CocoaError(.fileNoSuchFile) }
                } else {
                    lastExchange = Date()
                    sendToDrive(device, now: now)
                }
            } catch {
                written = nil
                log("Общая папка: место просмотра не записалось: \(error.localizedDescription)")
            }
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// The spot goes to Google at once when the watching stops (a pause, the
    /// player closed, the app left), and now and then while it goes on.
    private func sendToDrive(_ device: String, now: Bool) {
        guard SharedFolder.isDrive, GoogleAuth.shared.isConnected else { return }
        let watching = NowPlaying.shared.model?.playsOrWaits == true && UIApplication.shared.applicationState == .active
        let revision = written
        guard sentToDrive != revision else { return }
        Task {
            if await DriveSync.shared.sendOwn(device: device, now: now || !watching) { sentToDrive = revision }
        }
    }

    private nonisolated static func file(_ device: String, in root: URL) -> URL {
        SharedFolder.appFolder(in: root)
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent("\(device).json")
    }

    /// Another folder is in use now: everything is exchanged anew.
    func folderChanged() {
        written = nil
        sentToDrive = nil
        pulledAt = .distantPast
        lastExchange = nil
        Task {
            await pull(within: 20)
            push()
        }
    }

    /// Takes in what other devices wrote. Waits at most `within` seconds; a
    /// slower answer from iCloud is still taken in when it comes.
    /// `returning`: the app came back, so a paused player moves along too.
    func pull(maxAge: TimeInterval = 0, within: TimeInterval = 1.5, returning: Bool = false) async {
        guard SharedFolder.syncs, SharedFolder.mayBeShared else { return }
        if pulling == nil {
            guard Date().timeIntervalSince(pulledAt) > maxAge else { return }
            pulling = Task {
                await read(returning: returning)
                pulling = nil
            }
        }
        guard let running = pulling else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let once = Once { c.resume() }
            Task { await running.value; once.run() }
            DispatchQueue.main.asyncAfter(deadline: .now() + within) { once.run() }
        }
    }

    private func read(returning: Bool) async {
        let own = Self.device
        if SharedFolder.isDrive, GoogleAuth.shared.isConnected, let own, await DriveSync.shared.sync(device: own) {
            BackupManager.shared.reload()
        }
        let files: [ProgressFile]? = await reading.run {
            SharedFolder.withRoot { root in
                let dir = SharedFolder.appFolder(in: root).appendingPathComponent(Self.folder, isDirectory: true)
                // Without internet iCloud may never answer: let go after a while.
                let coordinator = NSFileCoordinator()
                let limit = DispatchWorkItem { coordinator.cancel() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: limit)
                defer { limit.cancel() }
                return SharedFolder.jsonFiles(in: dir).compactMap { f -> ProgressFile? in
                    guard f.url.deletingPathExtension().lastPathComponent != own else { return nil }
                    do {
                        return try ProgressFile.decode(SharedFolder.read(f.url, with: coordinator))
                    } catch {
                        log("Общая папка: файл \(f.url.lastPathComponent) не прочитан: \(error.localizedDescription)")
                        return nil
                    }
                }
            }
        }
        guard let files else {
            if SharedFolder.isPicked { log("Общая папка недоступна") }
            return
        }
        pulledAt = Date()
        lastExchange = pulledAt
        // This device's own file is there from the first launch on.
        defer { if written == nil { push() } }
        Store.shared.takeHidden(from: files)
        let fresh = SpotMerge.fresher(than: Store.shared.spots(), in: files)
        let before = Store.shared.take(fresh)
        let marked = Store.shared.takeMarks(from: files)
        if marked > 0 { log("С другого устройства: отметки серий, изменилось \(marked)") }
        let items = SyncItems.shared.take(files.compactMap(\.items))
        // Watched on another device, or «Удалять просмотренные» set there.
        DownloadManager.shared.removeWatched()
        if !items.isEmpty { log("С другого устройства: настройки, озвучки и пропуски, изменилось \(items.count)") }
        for s in fresh where s.removed != true { SiteSync.shared.learnEnding(slug: s.slug, episodeId: s.episodeId) }
        guard !before.isEmpty else { return }
        for s in fresh where before[s.slug] != nil {
            log(s.removed == true ? "С другого устройства: \(s.slug) убран из истории"
                : "С другого устройства: \(s.slug), \(s.episodeLabel) на \(Timecode.display(s.position))")
        }
        NowPlaying.shared.spotsChanged(before, returning: returning)
    }
}

/// Runs its body the first time only.
@MainActor
private final class Once {
    private var body: (() -> Void)?
    init(_ body: @escaping () -> Void) { self.body = body }
    func run() { body?(); body = nil }
}
