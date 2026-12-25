import Foundation

/// A transfer the player can ask to wait.
@MainActor
protocol PausableFetch: AnyObject {
    var isSuspended: Bool { get }
    func suspend()
    func resume()
}

/// Downloads a file in pieces from several servers at once: the same file is
/// on each of them, and each gives a connection only so much. The pieces go to the file in
/// order, so what is on disk is always its start without gaps, and whoever
/// goes on (the system, or the next launch) asks for the rest.
@MainActor
final class PartsFetcher: PausableFetch {
    typealias Get = @Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse)

    nonisolated static let piece: Int64 = 4_000_000
    /// Pieces asked for at once, and how many may wait for an earlier one.
    nonisolated static let connections = 8
    private static let ahead: Int64 = 16

    /// The servers still asked, the fastest first.
    private var urls: [URL]
    private let file: URL
    private let headers: [String: String]
    private let pieceSize: Int64
    private let get: Get
    private var sessions: [URLSession] = []
    private let disk = DispatchQueue(label: "parts-fetcher", qos: .utility)

    private var total: Int64?
    /// The next byte nobody has asked for, and the size of the file so far.
    private var next: Int64
    private var written: Int64
    private var waiting: [Int64: Data] = [:]
    private var writing = false
    private var cancelled = false
    private var failure: String?
    /// Bytes by server, for the log.
    private(set) var given: [String: Int64] = [:]
    /// The server's answer when it refused the file.
    private(set) var refusal: Int?
    private(set) var isSuspended = false
    private var progress: @MainActor (Int64, Int64) -> Void = { _, _ in }

    /// `get`: the request over the connection of this number.
    init(urls: [URL], file: URL, from: Int64, headers: [String: String], pieceSize: Int64 = PartsFetcher.piece, get: Get? = nil) {
        self.urls = urls
        self.file = file
        self.headers = headers
        self.pieceSize = pieceSize
        next = from
        written = from
        if let get {
            self.get = get
        } else {
            // A session each, or they would all share one connection.
            let all = (0..<Self.connections).map { _ in
                let cfg = URLSessionConfiguration.default
                cfg.timeoutIntervalForRequest = 30
                cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
                cfg.urlCache = nil
                return URLSession(configuration: cfg)
            }
            sessions = all
            self.get = { req, i in
                let (data, response) = try await all[i].data(for: req)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                return (data, http)
            }
        }
    }

    func suspend() { isSuspended = true }
    func resume() { isSuspended = false }

    func cancel() {
        cancelled = true
        sessions.forEach { $0.invalidateAndCancel() }
    }

    func run(progress: @escaping @MainActor (Int64, Int64) -> Void) async -> RangeFetcher.Outcome {
        self.progress = progress
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        // The first piece tells the size; then all the connections work.
        await fetchNext(0)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<Self.connections {
                group.addTask { while await self.more() { await self.fetchNext(i) } }
            }
        }
        sessions.forEach { $0.finishTasksAndInvalidate() }
        if cancelled { return .cancelled }
        if let total, written == total { return .done(total) }
        return .failed(failure ?? "оборвалось на \(ByteText.string(written))")
    }

    private var running: Bool { !cancelled && failure == nil }

    /// Waits for the player and for pieces left behind; false: nothing to ask for.
    private func more() async -> Bool {
        while running, let total, next < total {
            if !isSuspended, next - written < pieceSize * Self.ahead { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return false
    }

    private func fetchNext(_ connection: Int) async {
        let from = next
        if let total, from >= total { return }
        let to = min(from + pieceSize, total ?? .max)
        next = to
        // A dropped piece is asked for again, of the next server, three times
        // in all; a server that refuses the file is not asked any more.
        var drops = 0
        while running, !urls.isEmpty {
            let url = urls[(connection + drops) % urls.count]
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            req.setValue("bytes=\(from)-\(to - 1)", forHTTPHeaderField: "Range")
            do {
                let (data, http) = try await get(req, connection)
                guard running else { return }
                if http.statusCode == 416, total == nil, from > 0 {
                    // Asked past the end: the file is already whole.
                    total = from
                    return
                }
                let range = http.value(forHTTPHeaderField: "Content-Range") ?? ""
                let size = range.split(separator: "/").last.flatMap { Int64($0) }
                // Another size is another file.
                guard http.statusCode == 206, let size, total == nil || total == size else {
                    urls.removeAll { $0 == url }
                    if urls.isEmpty {
                        failure = "HTTP \(http.statusCode)"
                        refusal = http.statusCode
                    }
                    continue
                }
                if total == nil {
                    total = size
                    next = min(next, size)
                }
                guard Int64(data.count) == min(to, total ?? to) - from else { throw URLError(.networkConnectionLost) }
                given[url.host ?? "?", default: 0] += Int64(data.count)
                waiting[from] = data
                await write()
                return
            } catch {
                guard running else { return }
                drops += 1
                if drops == 3 { return failure = error.localizedDescription }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// What follows the end of the file goes to disk.
    private func write() async {
        guard !writing else { return }
        writing = true
        defer { writing = false }
        while running, let data = waiting.removeValue(forKey: written) {
            let file = file, at = written
            do {
                try await disk.run {
                    let h = try FileHandle(forWritingTo: file)
                    defer { try? h.close() }
                    try h.truncate(atOffset: UInt64(at))
                    try h.write(contentsOf: data)
                }
            } catch {
                return failure = error.localizedDescription
            }
            written += Int64(data.count)
            progress(written, total ?? 0)
        }
    }
}
