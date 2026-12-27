import AVFoundation
import Foundation

/// Reads a few minutes of sound from an mp4 on the server without the video:
/// only the file's index (moov) and the audio samples of that time are
/// fetched with Range requests and written, at their own places, into a
/// sparse copy of the file on the phone. AVAssetReader then decodes that copy
/// like any local file (it can't read files from the internet itself, and
/// exporting from the internet was refused by the server).
enum Mp4Audio {
    struct Failure: LocalizedError {
        let errorDescription: String?
        let retryable: Bool
        init(_ s: String, retryable: Bool = false) {
            errorDescription = s
            self.retryable = retryable
        }
    }

    struct TopBox {
        let offset: Int64
        let header: [UInt8]
    }

    /// What is needed to find the sound of any moment of the file.
    struct Index {
        let url: URL
        let length: Int64
        let prefix: [UInt8]
        let boxes: [TopBox]
        let moovOffset: Int64
        let moov: [UInt8]
        let moovHeader: Int
        /// The audio track's own clock.
        let timescale: Double
        let duration: Double
        /// Per audio sample: start in the track's clock, size, place in the file.
        let times: [Int64]
        let sizes: [Int32]
        let offsets: [Int64]
        /// Bytes fetched to build it.
        let fetched: Int64
    }

    struct Piece {
        /// The sparse copy on the phone; delete when done.
        let file: URL
        let fetched: Int64
        let ranges: Int
    }

    // MARK: Network

    /// Set for the episode on screen: its sound goes before the other
    /// loads in the background.
    @TaskLocal static var onScreen = false

    /// One byte range; fails rather than download the whole file when the
    /// server ignores Range.
    static func fetch(_ url: URL, _ from: Int64, _ to: Int64, headers: [String: String]) async throws -> (bytes: [UInt8], total: Int64?) {
        // The file the player streams has them, or brings them first.
        if let s = await StreamCache.bytes(url, from..<to) { return ([UInt8](s.data), s.total) }
        // A dropped connection or a pause in the background: up to two more tries.
        var attempt = 0
        while true {
            do {
                return try await fetchOnce(url, from, to, headers: headers)
            } catch let e as Failure {
                if !e.retryable { throw e }
                attempt += 1
                if attempt > 2 || Task.isCancelled { throw e }
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
            } catch {
                attempt += 1
                if attempt > 2 || Task.isCancelled { throw error }
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
            }
        }
    }

    private static func fetchOnce(_ url: URL, _ from: Int64, _ to: Int64, headers: [String: String]) async throws -> (bytes: [UInt8], total: Int64?) {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("bytes=\(from)-\(to - 1)", forHTTPHeaderField: "Range")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if KodikLines.serves(url) {
            let a = try await KodikLines.shared.bytes(url, from..<to, headers: headers, turn: onScreen ? .sound : .background)
            guard a.http.statusCode == 206 else {
                throw Failure("сервер ответил \(a.http.statusCode)", retryable: [429, 502, 503].contains(a.http.statusCode))
            }
            let total = a.http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int64($0) }
            return ([UInt8](a.data), total)
        }
        let (stream, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse else {
            stream.task.cancel()
            throw Failure("нет ответа сервера")
        }
        guard http.statusCode == 206 else {
            stream.task.cancel()
            let retryable = http.statusCode == 429 || http.statusCode == 503 || http.statusCode == 502
            throw Failure(http.statusCode == 200 ? "сервер не отдаёт части файла" : "сервер ответил \(http.statusCode)", retryable: retryable)
        }
        var total: Int64?
        if let cr = http.value(forHTTPHeaderField: "Content-Range"), let slash = cr.lastIndex(of: "/") {
            total = Int64(cr[cr.index(after: slash)...])
        }
        var out: [UInt8] = []
        out.reserveCapacity(Int(to - from))
        for try await b in stream {
            out.append(b)
            if out.count >= Int(to - from) { break }
        }
        stream.task.cancel()
        return (out, total)
    }

    // MARK: Index

    static func index(_ url: URL, headers: [String: String]) async throws -> Index {
        var fetched: Int64 = 0
        let first = try await fetch(url, 0, 65_536, headers: headers)
        fetched += Int64(first.bytes.count)
        guard let total = first.total, total > 0 else { throw Failure("сервер не назвал размер файла") }
        let prefix = first.bytes

        var boxes: [TopBox] = []
        var moov: [UInt8]?
        var moovOffset: Int64 = 0
        var moovHeader = 8
        var at: Int64 = 0
        while at + 8 <= total, boxes.count < 32 {
            var head: [UInt8]
            if at + 16 <= Int64(prefix.count) {
                head = Array(prefix[Int(at)..<Int(at + 16)])
            } else {
                let r = try await fetch(url, at, min(total, at + 16), headers: headers)
                fetched += Int64(r.bytes.count)
                head = r.bytes
            }
            guard head.count >= 8 else { break }
            var size = Int64(be32(head, 0))
            let type = String(bytes: head[4..<8], encoding: .ascii) ?? ""
            var headerLength = 8
            if size == 1 {
                guard head.count >= 16 else { break }
                size = Int64(bitPattern: be64(head, 8))
                headerLength = 16
            } else if size == 0 {
                size = total - at
            }
            guard size >= Int64(headerLength), size <= total - at else { throw Failure("непонятный файл (блок \(type))") }
            boxes.append(TopBox(offset: at, header: Array(head.prefix(headerLength))))
            if type == "moov" {
                moovOffset = at
                moovHeader = headerLength
                if at + size <= Int64(prefix.count) {
                    moov = Array(prefix[Int(at)..<Int(at + size)])
                } else {
                    guard size < 40_000_000 else { throw Failure("оглавление файла слишком большое") }
                    let r = try await fetch(url, at, at + size, headers: headers)
                    fetched += Int64(r.bytes.count)
                    moov = r.bytes
                }
            }
            at += size
        }
        guard let moov, moov.count > 8 else { throw Failure("в файле нет оглавления") }
        if children(moov, moovHeader, moov.count).contains(where: { $0.type == "mvex" }) {
            throw Failure("файл из фрагментов, так он не читается")
        }
        guard let track = audioTrack(moov, start: moovHeader) else { throw Failure("в файле нет звуковой дорожки") }
        return Index(url: url, length: total, prefix: prefix, boxes: boxes, moovOffset: moovOffset, moov: moov, moovHeader: moovHeader,
                     timescale: track.timescale, duration: track.duration,
                     times: track.times, sizes: track.sizes, offsets: track.offsets, fetched: fetched)
    }

    struct Track {
        let timescale: Double
        let duration: Double
        let times: [Int64]
        let sizes: [Int32]
        let offsets: [Int64]
    }

    /// The sample tables of the first sound track.
    static func audioTrack(_ moov: [UInt8], start: Int) -> Track? {
        for trak in children(moov, start, moov.count) where trak.type == "trak" {
            guard let mdia = child(moov, trak, "mdia"),
                  let hdlr = child(moov, mdia, "hdlr"), hdlr.end - hdlr.start >= 12,
                  String(bytes: moov[(hdlr.start + 8)..<(hdlr.start + 12)], encoding: .ascii) == "soun",
                  let mdhd = child(moov, mdia, "mdhd"),
                  let minf = child(moov, mdia, "minf"),
                  let stbl = child(moov, minf, "stbl"),
                  let stts = child(moov, stbl, "stts"),
                  let stsc = child(moov, stbl, "stsc")
            else { continue }

            // mdhd: the track's clock and length.
            let v = moov[mdhd.start]
            let timescale: Double
            let duration: Double
            if v == 1 {
                timescale = Double(be32(moov, mdhd.start + 20))
                duration = Double(be64(moov, mdhd.start + 24))
            } else {
                timescale = Double(be32(moov, mdhd.start + 12))
                duration = Double(be32(moov, mdhd.start + 16))
            }
            guard timescale > 0 else { continue }

            // stsz: sample sizes.
            var sizes: [Int32] = []
            if let stsz = child(moov, stbl, "stsz") {
                let fixed = be32(moov, stsz.start + 4)
                let count = Int(be32(moov, stsz.start + 8))
                if fixed != 0 {
                    sizes = Array(repeating: Int32(bitPattern: fixed), count: count)
                } else {
                    guard stsz.start + 12 + count * 4 <= stsz.end else { continue }
                    sizes.reserveCapacity(count)
                    for i in 0..<count { sizes.append(Int32(bitPattern: be32(moov, stsz.start + 12 + i * 4))) }
                }
            } else {
                continue
            }
            let sampleCount = sizes.count
            guard sampleCount > 0 else { continue }

            // stts: when each sample starts.
            var times: [Int64] = []
            times.reserveCapacity(sampleCount)
            var t: Int64 = 0
            let sttsCount = Int(be32(moov, stts.start + 4))
            for e in 0..<sttsCount {
                let p = stts.start + 8 + e * 8
                guard p + 8 <= stts.end else { break }
                let n = Int(be32(moov, p))
                let delta = Int64(be32(moov, p + 4))
                for _ in 0..<n where times.count < sampleCount {
                    times.append(t)
                    t += delta
                }
            }
            while times.count < sampleCount { times.append(t) }

            // stco / co64: where each chunk starts.
            var chunks: [Int64] = []
            if let stco = child(moov, stbl, "stco") {
                let n = Int(be32(moov, stco.start + 4))
                for i in 0..<n where stco.start + 8 + i * 4 + 4 <= stco.end {
                    chunks.append(Int64(be32(moov, stco.start + 8 + i * 4)))
                }
            } else if let co64 = child(moov, stbl, "co64") {
                let n = Int(be32(moov, co64.start + 4))
                for i in 0..<n where co64.start + 8 + i * 8 + 8 <= co64.end {
                    chunks.append(Int64(bitPattern: be64(moov, co64.start + 8 + i * 8)))
                }
            }
            guard !chunks.isEmpty else { continue }

            // stsc: how many samples each chunk holds.
            var runs: [(first: Int, perChunk: Int)] = []
            let stscCount = Int(be32(moov, stsc.start + 4))
            for e in 0..<stscCount {
                let p = stsc.start + 8 + e * 12
                guard p + 12 <= stsc.end else { break }
                runs.append((Int(be32(moov, p)), Int(be32(moov, p + 4))))
            }
            guard !runs.isEmpty else { continue }

            var offsets: [Int64] = []
            offsets.reserveCapacity(sampleCount)
            var sample = 0
            for (r, run) in runs.enumerated() {
                let lastChunk = r + 1 < runs.count ? runs[r + 1].first - 1 : chunks.count
                guard run.first >= 1, lastChunk >= run.first else { continue }
                for c in run.first...lastChunk where c <= chunks.count {
                    var o = chunks[c - 1]
                    for _ in 0..<run.perChunk where sample < sampleCount {
                        offsets.append(o)
                        o += Int64(sizes[sample])
                        sample += 1
                    }
                }
            }
            guard offsets.count == sampleCount else { continue }
            return Track(timescale: timescale, duration: duration / timescale, times: times, sizes: sizes, offsets: offsets)
        }
        return nil
    }

    // MARK: Sound of a time range

    /// Fetches the audio samples between two moments into a sparse copy.
    /// `limit`: at most this many requests. The servers answer each slowly:
    /// 32 big ones bring five minutes twice as fast as 260 small ones, with
    /// a tenth more to fetch; Kodik's wants even fewer. `turn` is waited for
    /// before each request.
    static func piece(_ index: Index, from t0: Double, to t1: Double, headers: [String: String],
                      limit: Int = 32, turn: @escaping @Sendable () async -> Void = {}) async throws -> Piece {
        let a = Int64(max(0, t0 - 2) * index.timescale)
        let b = Int64((t1 + 2) * index.timescale)
        // The audio samples only: between them lie the video's, which are
        // much bigger (merging across them fetched the video too, 30 MB for
        // four minutes).
        var exact: [(Int64, Int64)] = []
        for i in 0..<index.times.count {
            let t = index.times[i]
            if t < a { continue }
            if t > b { break }
            let start = index.offsets[i]
            let end = start + Int64(index.sizes[i])
            if let last = exact.last, start >= last.0, start <= last.1 + 512 {
                exact[exact.count - 1].1 = max(last.1, end)
            } else {
                exact.append((start, end))
            }
        }
        guard !exact.isEmpty else { throw Failure("в этом месте файла нет звука") }
        // Kodik's files have a little sound between every two frames: in
        // ranges its sound came with the video, 51 MB for 3.4 MB of sound.
        // Its server gives many ranges in one answer, so only the sound comes.
        if KodikLines.serves(index.url), let many = try? await soundOnly(index, exact, headers: headers, turn: turn) {
            return try write(index, many.parts, fetched: many.fetched, ranges: many.requests)
        }
        // Too many small requests take long: the closest ones are joined
        // until at most `limit` remain.
        var ranges = exact
        if exact.count > limit {
            var gaps: [Int64] = []
            for i in 1..<exact.count { gaps.append(max(0, exact[i].0 - exact[i - 1].1)) }
            let cut = gaps.sorted()[exact.count - limit - 1]
            ranges = [exact[0]]
            for i in 1..<exact.count {
                if gaps[i - 1] <= cut, exact[i].0 >= ranges[ranges.count - 1].0 {
                    ranges[ranges.count - 1].1 = max(ranges[ranges.count - 1].1, exact[i].1)
                } else {
                    ranges.append(exact[i])
                }
            }
        }

        // Several requests at a time.
        var parts: [(Int64, [UInt8])] = []
        var fetched: Int64 = 0
        let url = index.url
        try await withThrowingTaskGroup(of: (Int64, [UInt8]).self) { group in
            var next = 0
            func add() {
                let r = ranges[next]
                next += 1
                group.addTask {
                    await turn()
                    return (r.0, try await fetch(url, r.0, r.1, headers: headers).bytes)
                }
            }
            while next < ranges.count && next < 4 { add() }
            while let done = try await group.next() {
                parts.append(done)
                fetched += Int64(done.1.count)
                if next < ranges.count { add() }
            }
        }

        return try write(index, parts, fetched: fetched, ranges: ranges.count)
    }

    /// The sparse copy: the index and the fetched pieces at their places.
    private static func write(_ index: Index, _ parts: [(Int64, [UInt8])], fetched: Int64, ranges: Int) throws -> Piece {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw Failure("не создался файл") }
        do {
            let h = try FileHandle(forWritingTo: file)
            defer { try? h.close() }
            try h.truncate(atOffset: UInt64(index.length))
            func put(_ offset: Int64, _ bytes: [UInt8]) throws {
                try h.seek(toOffset: UInt64(offset))
                try h.write(contentsOf: Data(bytes))
            }
            try put(0, index.prefix)
            for box in index.boxes { try put(box.offset, box.header) }
            try put(index.moovOffset, index.moov)
            for (offset, bytes) in parts { try put(offset, bytes) }
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return Piece(file: file, fetched: fetched, ranges: ranges)
    }

    /// Ranges in one request's header: the server refused one of 4.5 KB.
    static let rangesHeader = 2_400
    /// Bytes in one answer: past a piece, a connection is slowed down.
    static let answerBytes = Int(KodikLines.piece) - 16_000

    /// The exact ranges asked many at a time (multipart/byteranges), up to
    /// four requests at once. Nil: the server gives them one by one only.
    static func soundOnly(_ index: Index, _ exact: [(Int64, Int64)], headers: [String: String],
                          turn: @escaping @Sendable () async -> Void,
                          lines: KodikLines = .shared) async throws -> (parts: [(Int64, [UInt8])], fetched: Int64, requests: Int)? {
        var batches: [[(Int64, Int64)]] = [[]]
        var chars = 0, bytes = 0
        for r in exact {
            let text = "\(r.0)-\(r.1 - 1),"
            if !batches[batches.count - 1].isEmpty,
               chars + text.count > rangesHeader || bytes + Int(r.1 - r.0) > answerBytes {
                batches.append([])
                chars = 0
                bytes = 0
            }
            batches[batches.count - 1].append(r)
            chars += text.count
            bytes += Int(r.1 - r.0)
        }
        // One request first: if the server answers it whole, the rest go the same way.
        let url = index.url
        let turnOf: KodikLines.Turn = onScreen ? .sound : .background
        @Sendable func ask(_ batch: [(Int64, Int64)]) async throws -> ([(Int64, [UInt8])], Int64) {
            await turn()
            var req = URLRequest(url: url, timeoutInterval: 20)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            req.setValue("bytes=" + batch.map { "\($0.0)-\($0.1 - 1)" }.joined(separator: ","), forHTTPHeaderField: "Range")
            var tries = 0
            while true {
                do {
                    let a = try await lines.get(req, turn: turnOf)
                    guard a.http.statusCode == 206 else {
                        throw Failure("сервер ответил \(a.http.statusCode)", retryable: [429, 502, 503].contains(a.http.statusCode))
                    }
                    guard let parts = Self.parts(a.data, type: a.http.value(forHTTPHeaderField: "Content-Type"),
                                                 range: a.http.value(forHTTPHeaderField: "Content-Range")),
                          parts.count == batch.count,
                          zip(parts, batch).allSatisfy({ $0.0.0 == $0.1.0 && Int64($0.0.1.count) == $0.1.1 - $0.1.0 })
                    else { throw Failure("сервер не отдаёт много частей сразу") }
                    return (parts, Int64(a.data.count))
                } catch {
                    // A dropped connection or a busy server: up to two more tries.
                    if let e = error as? Failure, !e.retryable { throw e }
                    tries += 1
                    if tries > 2 || Task.isCancelled { throw error }
                    try await Task.sleep(nanoseconds: UInt64(tries) * 1_500_000_000)
                }
            }
        }
        guard let first = batches.first, !first.isEmpty else { return nil }
        let head = try await ask(first)
        var parts = head.0
        var fetched = head.1
        try await withThrowingTaskGroup(of: ([(Int64, [UInt8])], Int64).self) { group in
            var next = 1
            func add() {
                let b = batches[next]
                next += 1
                group.addTask { try await ask(b) }
            }
            while next < batches.count && next < 5 { add() }
            while let done = try await group.next() {
                parts += done.0
                fetched += done.1
                if next < batches.count { add() }
            }
        }
        return (parts, fetched, batches.count)
    }

    /// The pieces of a 206 answer: many (multipart/byteranges) or one.
    static func parts(_ body: Data, type: String?, range: String?) -> [(Int64, [UInt8])]? {
        let b = [UInt8](body)
        guard let type, type.lowercased().hasPrefix("multipart/byteranges") else {
            // A single range comes as it is.
            guard let start = range.flatMap(Self.rangeStart) else { return nil }
            return [(start, b)]
        }
        guard let mark = type.components(separatedBy: "boundary=").last?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) else { return nil }
        let dashes = [UInt8](("--" + mark).utf8)
        let gap: [UInt8] = [13, 10, 13, 10]
        var out: [(Int64, [UInt8])] = []
        var at = 0
        func find(_ what: [UInt8], from: Int) -> Int? {
            guard what.count <= b.count else { return nil }
            var i = from
            while i + what.count <= b.count {
                if b[i] == what[0], Array(b[i..<(i + what.count)]) == what { return i }
                i += 1
            }
            return nil
        }
        while let m = find(dashes, from: at) {
            let after = m + dashes.count
            // "--" after the mark: the end.
            if after + 1 < b.count, b[after] == 45, b[after + 1] == 45 { break }
            guard let end = find(gap, from: after) else { return nil }
            let head = String(decoding: b[after..<end], as: UTF8.self)
            guard let line = head.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-range:") }),
                  let value = line.split(separator: ":", maxSplits: 1).last.map(String.init),
                  let (first, last) = Self.rangeBounds(value) else { return nil }
            let from = end + gap.count
            let to = from + Int(last - first + 1)
            guard to <= b.count else { return nil }
            out.append((first, Array(b[from..<to])))
            at = to
        }
        return out.isEmpty ? nil : out
    }

    /// "bytes 100-199/5000" → 100…199.
    static func rangeBounds(_ value: String) -> (Int64, Int64)? {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard let spec = v.split(separator: " ").last?.split(separator: "/").first else { return nil }
        let ends = spec.split(separator: "-")
        guard ends.count == 2, let a = Int64(ends[0]), let z = Int64(ends[1]) else { return nil }
        return (a, z)
    }

    static func rangeStart(_ value: String) -> Int64? { rangeBounds(value)?.0 }

    // MARK: Boxes

    struct Box {
        let type: String
        /// Content start (after the header) and end, in the buffer.
        let start: Int
        let end: Int
    }

    static func children(_ d: [UInt8], _ from: Int, _ to: Int) -> [Box] {
        var out: [Box] = []
        var at = from
        while at + 8 <= to {
            var size = Int(be32(d, at))
            var header = 8
            if size == 1, at + 16 <= to {
                size = Int(clamping: be64(d, at + 8))
                header = 16
            } else if size == 0 {
                size = to - at
            }
            guard size >= header, size <= to - at else { break }
            let type = String(bytes: d[(at + 4)..<(at + 8)], encoding: .ascii) ?? ""
            out.append(Box(type: type, start: at + header, end: at + size))
            at += size
        }
        return out
    }

    static func child(_ d: [UInt8], _ parent: Box, _ type: String) -> Box? {
        children(d, parent.start, parent.end).first { $0.type == type }
    }

    static func be32(_ d: [UInt8], _ i: Int) -> UInt32 {
        guard i + 4 <= d.count else { return 0 }
        return UInt32(d[i]) << 24 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 8 | UInt32(d[i + 3])
    }

    static func be64(_ d: [UInt8], _ i: Int) -> UInt64 {
        UInt64(be32(d, i)) << 32 | UInt64(be32(d, i + 4))
    }
}
