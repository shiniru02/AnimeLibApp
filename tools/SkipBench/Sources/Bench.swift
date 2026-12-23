import Foundation

struct Opts {
    var slug = "12--one-piece-anime"
    var team = "Shachiburi"
    var first = 1150
    var count = 20
    var fresh = true
    var cold = false
    var fullLimit = 400
    var out = "results"
    var probe: String?
    var dump = false
    var cachePCM = false
    var study = false
    var replay = false
    var pprobe: String?
    init() {
        var a = Array(CommandLine.arguments.dropFirst())
        while !a.isEmpty {
            let k = a.removeFirst()
            switch k {
            case "--first": first = Int(a.removeFirst())!
            case "--count": count = Int(a.removeFirst())!
            case "--team": team = a.removeFirst()
            case "--keep": fresh = false
            case "--cold": cold = true
            case "--full-limit": fullLimit = Int(a.removeFirst())!
            case "--out": out = a.removeFirst()
            case "--probe": probe = a.removeFirst()
            case "--dump": dump = true
            case "--cache-pcm": cachePCM = true
            case "--study": study = true
            case "--replay": replay = true
            case "--pprobe": pprobe = a.removeFirst()
            default: fatalError("unknown \(k)")
            }
        }
    }
}

struct Seg: Codable {
    let kind: String
    let from: Double
    let to: Double
    init(_ s: SkipSegment) { kind = s.kind.rawValue; from = s.from; to = s.to }
    init(kind: String, from: Double, to: Double) { self.kind = kind; self.from = from; self.to = to }
}

struct Row: Codable {
    var number = ""
    var id = 0
    var duration = 0.0
    var problem: String?
    // 1. neighbours
    var m1: [Seg] = []
    var m1Time = 0.0
    var m1MB = 0.0
    var m1Note = ""
    // bases
    var kodik: [Seg] = []
    var aniskip: [Seg] = []
    var animeskip: [Seg] = []
    /// AniSkip as it is, without the app's shift.
    var aniskipRaw: [Seg]? = nil
    /// Strict agreement with four neighbours over the whole sound.
    var truth: [Seg]? = nil
    // 2. previous / next episode
    var recap: Seg?
    var preview: Seg?
    /// 2b: what is left after the ending.
    var previewAfterEnding: Seg? = nil
    var m2Time = 0.0
    var m2MB = 0.0
    var m2Note = ""
    // 3. SoundAnalysis
    var saOp: Seg?
    var saEd: Seg?
    var refinedOp: Seg?
    var refinedEd: Seg?
    var m3Time = 0.0
    var m3MB = 0.0
}

@main
struct Main {
    static func main() async {
        let o = Opts()
        let fm = FileManager.default
        let work = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("work")
        try? fm.createDirectory(at: work.appendingPathComponent("full"), withIntermediateDirectories: true)
        if o.fresh {
            for d in ["Library/Application Support/Skips4", "Library/Caches/SkipFeatures"] {
                try? fm.removeItem(at: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(d))
            }
        }
        print("Дом стенда: \(NSHomeDirectory())")
        do {
            try await Bench(o: o, work: work).run()
        } catch {
            print("Ошибка: \(error.localizedDescription)")
            exit(1)
        }
    }
}

final class Bench {
    let o: Opts
    let work: URL
    var rows: [String: Row] = [:]
    var dubs: [String: Translation] = [:]
    var lists: [String: [Translation]] = [:]
    var eps: [String: Episode] = [:]
    var indexes: [String: Mp4Audio.Index] = [:]

    init(o: Opts, work: URL) { self.o = o; self.work = work }

    func say(_ s: String) { print(s); fflush(stdout) }

    func run() async throws {
        let all = try await API.shared.episodes(o.slug)
        let animeJSON = try await API.shared.call("/anime/\(o.slug)")
        guard let anime = Anime(animeJSON.data) else { throw Audio.Failure(errorDescription: "тайтл не найден") }
        if let p = o.probe, let n = Int(p) {
            for k in [n - 1, n, n + 1] {
                let s = String(k)
                guard let ep = all.first(where: { $0.number == s }) else { continue }
                eps[s] = ep
                let r = try await API.shared.episode(ep.id)
                dubs[s] = r.translations.first { $0.isKodik && $0.team == o.team && $0.typeId == 2 }
            }
            let prev = try await full(String(n - 1)).f, cur = try await full(p).f, next = try await full(String(n + 1)).f
            Probe.timeline(cur, prev, from: 0, to: 420, label: "\(n) начало ↔ вся \(n - 1)")
            Probe.timeline(cur, next, from: cur.fileLength - 240, to: cur.fileLength, label: "\(n) конец ↔ вся \(n + 1)")
            return
        }
        let numbers = (o.first - 1...o.first + o.count).map(String.init)
        if let p = o.pprobe {
            let parts = p.split(separator: ":").map(String.init)
            let a = parts[0], b = parts[1]
            let from = parts.count > 2 ? Double(parts[2])! : 0, to = parts.count > 3 ? Double(parts[3])! : 300
            guard let ia = all.first(where: { $0.number == a })?.id, let ib = all.first(where: { $0.number == b })?.id,
                  let sa = PCM.load(work, ia), let sb = PCM.load(work, ib) else { print("нет звука"); return }
            let fa = PCM.features(sa, from: from, to: to)
            let fb = PCM.features(sb, from: 0, to: Double(sb.count) / SkipDetector.sampleRate)
            Probe.timeline(fa, fb, from: from, to: to, label: "\(a) \(Timecode.display(from))–\(Timecode.display(to)) ↔ вся \(b)")
            return
        }
        if o.cachePCM || o.study {
            var ids: [String: Int] = [:]
            for n in numbers { ids[n] = all.first { $0.number == n }?.id }
            if o.cachePCM {
                for n in numbers {
                    guard let id = ids[n], PCM.load(work, id) == nil else { continue }
                    for attempt in 1...4 {
                        do {
                            let r = try await API.shared.episode(id)
                            guard let t = r.translations.first(where: { $0.isKodik && $0.team == o.team && $0.typeId == 2 }) else { break }
                            let started = Date()
                            let idx = try await Audio.index(t)
                            var samples: [Float] = []
                            var fetched = idx.fetched
                            var a = 0.0
                            while a < idx.duration {
                                let b = min(idx.duration, a + 120)
                                var clip: Audio.Clip?
                                for k in 1...6 {
                                    do { clip = try await Audio.read(idx, from: a, to: b, limit: 60, want16: false); break }
                                    catch { say("  кусок \(Int(a)) с, попытка \(k): \(error.localizedDescription)"); try? await Task.sleep(nanoseconds: UInt64(k) * 3_000_000_000) }
                                }
                                guard let clip else { throw Audio.Failure(errorDescription: "кусок \(Int(a)) с не прочитался") }
                                let want = Int((b - a) * SkipDetector.sampleRate)
                                var part = Array(clip.samples8.prefix(want))
                                if part.count < want { part += [Float](repeating: 0, count: want - part.count) }
                                samples += part
                                fetched += clip.fetched
                                a = b
                            }
                            PCM.save(work, id, samples)
                            say("звук \(n): \(String(format: "%.1f", Double(fetched) / 1_048_576)) МБ, \(Int(Date().timeIntervalSince(started))) с")
                            break
                        } catch {
                            say("звук \(n), попытка \(attempt): \(error.localizedDescription)")
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                        }
                    }
                }
            }
            if o.study {
                try await Study(episodes: all, replay: o.replay, cold: o.cold, numbers: numbers, ids: ids, work: work, team: o.team, anime: anime)
                    .run(out: work.deletingLastPathComponent().appendingPathComponent(o.out))
            }
            return
        }
        if o.dump {
            var ids: [String: Int] = [:]
            for n in numbers { ids[n] = all.first { $0.number == n }?.id }
            Offline.dump(numbers: numbers, ids: ids, work: work, limit: o.fullLimit)
            return
        }
        let targets = Array(numbers.dropFirst().dropLast())
        for n in numbers {
            guard let ep = all.first(where: { $0.number == n }) else { continue }
            eps[n] = ep
            let r = try await API.shared.episode(ep.id)
            lists[n] = r.translations
            dubs[n] = r.translations.first { $0.isKodik && $0.team == o.team && $0.typeId == 2 }
                ?? r.translations.first { $0.isKodik && $0.team == o.team }
            var row = Row(); row.number = n; row.id = ep.id
            if dubs[n] == nil { row.problem = "нет озвучки \(o.team)" }
            rows[n] = row
        }
        say("Серии \(numbers.first!)–\(numbers.last!), с озвучкой \(o.team): \(dubs.count) из \(numbers.count)")

        // 1. The app's own search, episode after episode as when watching.
        for n in numbers {
            guard let ep = eps[n], let t = dubs[n] else { continue }
            if o.cold {
                for d in ["Library/Application Support/Skips4", "Library/Caches/SkipFeatures"] {
                    try? FileManager.default.removeItem(at: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(d))
                }
            }
            say("— Способ 1, серия \(n)")
            let mark = BenchLog.mark()
            let started = Date()
            let found = await SkipDetector.shared.segments(slug: o.slug, anime: anime, episodes: all, episode: ep, translation: t)
            let secs = Date().timeIntervalSince(started)
            var mb = 0.0
            for line in BenchLog.since(mark) {
                if let r = line.range(of: #"скачано ([0-9.]+) МБ"#, options: .regularExpression) {
                    mb = Double(line[r].split(separator: " ")[1]) ?? 0
                }
            }
            rows[n]!.m1 = (found ?? []).map(Seg.init)
            rows[n]!.m1Time = secs
            rows[n]!.m1MB = mb
            if found == nil { rows[n]!.m1Note = await SkipDetector.shared.problem(episode: ep.id, translation: t) ?? "не проверилось" }
            say("  \(SkipDetector.describe(found ?? [])) · \(String(format: "%.1f", secs)) с · \(mb) МБ")
        }

        // The bases, for comparison.
        let malId = await OpenSkips.shared.resolveMalId(anime: anime)
        for n in targets {
            guard let ep = eps[n], let t = dubs[n] else { continue }
            do {
                let idx = try await index(n)
                rows[n]!.duration = idx.duration
            } catch { rows[n]!.problem = "файл не открылся: \(error.localizedDescription)"; continue }
            let d = rows[n]!.duration
            let introEnd = rows[n]!.m1.first { $0.kind == "intro" && $0.from < 1 }?.to
            rows[n]!.kodik = await OpenSkips.shared.fetchKodik(episodeId: ep.id, target: t, candidates: OpenSkips.ownKodik(lists[n] ?? [], for: t),
                                                               duration: d, own: true).map(Seg.init)
            if let malId, let num = Int(n) {
                rows[n]!.aniskip = await OpenSkips.shared.fetchAniSkip(malId: malId, epNum: num, epLabel: n, duration: d, introEnd: introEnd).map(Seg.init)
            }
            if let num = Int(n) {
                rows[n]!.animeskip = await OpenSkips.shared.fetchAnimeSkip(anime: anime, epNum: num, duration: d, introEnd: introEnd).map(Seg.init)
            }
        }

        // 2 and 3.
        for n in targets {
            guard rows[n]?.problem == nil, let i = numbers.firstIndex(of: n) else { continue }
            say("— Способы 2 и 3, серия \(n)")
            do { try await borrowedAndSound(n, prev: numbers[i - 1], next: numbers[i + 1]) }
            catch { rows[n]!.m2Note = "ошибка: \(error.localizedDescription)"; say("  ошибка: \(error.localizedDescription)") }
        }

        let ordered = targets.compactMap { rows[$0] }
        try Report(rows: ordered, opts: o).write(to: work.deletingLastPathComponent().appendingPathComponent(o.out))
    }

    func index(_ n: String) async throws -> Mp4Audio.Index {
        if let i = indexes[n] { return i }
        guard let t = dubs[n] else { throw Audio.Failure(errorDescription: "нет озвучки") }
        let i = try await Audio.index(t)
        indexes[n] = i
        return i
    }

    struct FullMeta: Codable { let fetched: Int64; let seconds: Double; let ranges: Int }

    /// The whole episode's sound features (kept between runs).
    func full(_ n: String) async throws -> (f: SkipDetector.Features, meta: FullMeta) {
        guard let id = eps[n]?.id else { throw Audio.Failure(errorDescription: "нет серии \(n)") }
        let bin = work.appendingPathComponent("full/\(id)-L\(o.fullLimit).bin")
        let js = work.appendingPathComponent("full/\(id)-L\(o.fullLimit).json")
        if let f = SkipDetector.Features.load(bin), let d = try? Data(contentsOf: js),
           let m = try? JSONDecoder().decode(FullMeta.self, from: d) { return (f, m) }
        let started = Date()
        let idx = try await index(n)
        let clip = try await Audio.read(idx, from: 0, to: idx.duration, limit: o.fullLimit, want16: false)
        let f = SkipDetector.makeFeatures(clip.samples8, start: 0, fileLength: idx.duration)
        let m = FullMeta(fetched: clip.fetched + idx.fetched, seconds: Date().timeIntervalSince(started), ranges: clip.ranges)
        f.save(bin)
        try JSONEncoder().encode(m).write(to: js)
        say("  вся серия \(n): \(String(format: "%.1f", Double(m.fetched) / 1_048_576)) МБ, \(m.ranges) запросов, \(String(format: "%.0f", m.seconds)) с")
        return (f, m)
    }

    func borrowedAndSound(_ n: String, prev: String, next: String) async throws {
        let idx = try await index(n)
        let d = idx.duration
        let mb = { (b: Int64) in Double(b) / 1_048_576 }
        let headEnd = min(420, d * 0.45)
        let tailStart = max(d - 240, d * 0.6)
        let head = try await Audio.read(idx, from: 0, to: headEnd, limit: 16, want16: true)
        let tail = try await Audio.read(idx, from: tailStart, to: d, limit: 16, want16: true)
        let headF = SkipDetector.makeFeatures(head.samples8, start: 0, fileLength: d)
        let tailF = SkipDetector.makeFeatures(tail.samples8, start: tailStart, fileLength: d)
        let readMB = mb(head.fetched + tail.fetched + idx.fetched)
        let readSecs = head.seconds + tail.seconds

        // 2.
        let started = Date()
        let m1 = rows[n]!.m1
        let p = try await full(prev)
        let x = try await full(next)
        let ranges = { (list: [Seg]) in list.map { $0.from...$0.to } }
        let op = m1.first { $0.kind == "opening" }.map { SkipSegment(kind: .opening, from: $0.from, to: $0.to) }
        let atStart = m1.filter { $0.kind == "opening" || $0.kind == "intro" }
        let atEnd = m1.filter { $0.kind == "ending" || $0.kind == "outro" }
        let prevLen = rows[prev]?.duration ?? p.f.fileLength
        let nextLen = x.f.fileLength
        let rc = Borrowed.clusters(target: headF, ref: p.f, skipTarget: ranges(atStart),
                                   skipRef: ranges(rows[prev]?.m1 ?? []) + [max(0, prevLen - 60)...prevLen])
        let pc = Borrowed.clusters(target: tailF, ref: x.f, skipTarget: ranges(atEnd),
                                   skipRef: ranges(rows[next]?.m1 ?? []) + [max(0, nextLen - 90)...nextLen])
        rows[n]!.recap = Borrowed.recap(rc, opening: op).map(Seg.init)
        rows[n]!.preview = Borrowed.preview(pc, fileLength: d).map { Seg(kind: "preview", from: $0.from, to: $0.to) }
        let describe = { (cl: [Borrowed.Cluster]) in
            cl.filter { $0.covered >= 4 }.map { "\(Timecode.display($0.from))–\(Timecode.display($0.to)) (\(Int($0.covered)) с, \($0.pieces) кусков)" }.joined(separator: "; ")
        }
        rows[n]!.m2Note = "в начале: \(describe(rc)) | в конце: \(describe(pc))"
        say("  2: \(rows[n]!.m2Note)")
        rows[n]!.m2Time = readSecs + p.meta.seconds + x.meta.seconds + Date().timeIntervalSince(started)
        rows[n]!.m2MB = readMB + mb(p.meta.fetched + x.meta.fetched)

        // 3.
        let s0 = Date()
        let hr = try Sound.classify(head.samples16, start: 0)
        let tr = try Sound.classify(tail.samples16, start: tailStart)
        if let s = Sound.longestSong(hr) { rows[n]!.saOp = Seg(kind: "opening", from: s.from, to: s.to) }
        if let s = Sound.longestSong(tr, minLength: 40) { rows[n]!.saEd = Seg(kind: "ending", from: s.from, to: s.to) }
        if let o = m1.first(where: { $0.kind == "opening" }) {
            rows[n]!.refinedOp = Seg(kind: "opening", from: Sound.snap(o.from, rows: hr, rising: true) ?? o.from,
                                     to: Sound.snap(o.to, rows: hr, rising: false) ?? o.to)
        }
        if let e = m1.first(where: { $0.kind == "ending" }) {
            rows[n]!.refinedEd = Seg(kind: "ending", from: Sound.snap(e.from, rows: tr, rising: true) ?? e.from,
                                     to: Sound.snap(e.to, rows: tr, rising: false) ?? e.to)
        }
        rows[n]!.m3Time = readSecs + Date().timeIntervalSince(s0)
        rows[n]!.m3MB = readMB
        say("  3: ОП \(rows[n]!.saOp.map { "\(Timecode.display($0.from))–\(Timecode.display($0.to))" } ?? "—"), ЭД \(rows[n]!.saEd.map { "\(Timecode.display($0.from))–\(Timecode.display($0.to))" } ?? "—")")
        // Keep the classifier's curve for later study.
        let curve = (hr + tr).map { String(format: "%.1f\t%.2f\t%.2f\t%.2f", $0.t, $0.music, $0.singing, $0.speech) }.joined(separator: "\n")
        try? curve.write(to: work.appendingPathComponent("sa-\(n).tsv"), atomically: true, encoding: .utf8)
    }
}
