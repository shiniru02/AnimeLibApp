import Foundation

/// Every method on sound kept on disk: same features as the app makes, no traffic.
struct Study {
    var episodes: [Episode] = []
    var replay = false
    var cold = false
    let numbers: [String]
    let ids: [String: Int]
    let work: URL
    let team: String
    let anime: Anime

    /// The core of SkipDetector.detect for one episode, with nothing remembered:
    /// head, late head when the head had no whole opening, tail; each against both neighbours.
    static func method1(_ t: [Float], _ p: [Float]?, _ x: [Float]?) -> [SkipSegment] {
        let d = Double(t.count) / SkipDetector.sampleRate
        var found: [SkipSegment] = []
        func merge(_ segs: [SkipSegment]) {
            var merged = found
            for s in segs where !merged.contains(where: { min($0.to, s.to) - max($0.from, s.from) > 5 }) { merged.append(s) }
            found = SkipDetector.merge(merged)
        }
        for part in [SkipDetector.Part.head, .headLate, .tail] {
            if part == .headLate, found.contains(where: { $0.kind == .opening && $0.to - $0.from >= 55 }) || d < 900 { continue }
            func clip(_ s: [Float]) -> SkipDetector.Features? {
                let len = Double(s.count) / SkipDetector.sampleRate
                guard let r = SkipDetector.range(duration: len, part: part) else { return nil }
                return PCM.features(s, from: r.start.seconds, to: r.start.seconds + r.duration.seconds)
            }
            guard let target = clip(t) else { continue }
            let refs = [p, x].compactMap { $0 }.compactMap(clip)
            guard !refs.isEmpty else { continue }
            var notes: [String] = []
            merge(SkipDetector.compare(target, refs, part: part, notes: &notes))
        }
        return found.sorted { $0.from < $1.from }
    }

    static func aniskipRaw(_ mal: Int, _ ep: Int) async -> [Seg] {
        let url = URL(string: "https://api.aniskip.com/v2/skip-times/\(mal)/\(ep)?types=op&types=ed&types=recap&types=mixed-op&episodeLength=0")!
        guard let (data, _) = try? await URLSession.shared.data(from: url), let j = try? JSON.parse(data) else { return [] }
        return j["results"].array.compactMap { it in
            guard let a = it["interval"]["startTime"].double, let b = it["interval"]["endTime"].double else { return nil }
            let k = it["skipType"].string ?? ""
            let kind = k.contains("op") ? "opening" : k == "ed" ? "ending" : k == "recap" ? "recap" : k
            return Seg(kind: kind, from: a, to: b)
        }
    }

    /// The app's own SkipDetector, episode after episode, on sound put into its cache beforehand.
    func replayApp(_ pcm: [String: [Float]]) async -> [String: (segs: [SkipSegment], secs: Double)] {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory())
        for d in ["Library/Application Support/Skips4", "Library/Caches/SkipFeatures"] { try? fm.removeItem(at: home.appendingPathComponent(d)) }
        var dubs: [String: Translation] = [:]
        for n in numbers {
            guard let id = ids[n], let r = try? await API.shared.episode(id) else { continue }
            dubs[n] = r.translations.first { $0.isKodik && $0.team == team && $0.typeId == 2 }
        }
        func fill() {
            for n in numbers {
                guard let id = ids[n], let s = pcm[n], let t = dubs[n] else { continue }
                let d = Double(s.count) / SkipDetector.sampleRate
                for part in [SkipDetector.Part.head, .headLate, .tail, .quick] {
                    guard let r = SkipDetector.range(duration: d, part: part) else { continue }
                    PCM.features(s, from: r.start.seconds, to: r.start.seconds + r.duration.seconds)
                        .save(SkipDetector.cacheFolder.appendingPathComponent("\(id)-\(SkipDetector.teamKey(t))-\(part.rawValue).bin"))
                }
            }
        }
        fill()
        var out: [String: (segs: [SkipSegment], secs: Double)] = [:]
        for n in numbers {
            guard let id = ids[n], let ep = episodes.first(where: { $0.id == id }), let t = dubs[n] else { continue }
            if cold {
                try? fm.removeItem(at: home.appendingPathComponent("Library/Application Support/Skips4"))
            }
            let started = Date()
            let segs = await SkipDetector.shared.segments(slug: anime.slug, anime: anime, episodes: episodes, episode: ep, translation: t) ?? []
            out[n] = (segs, Date().timeIntervalSince(started))
            print("повтор \(n): \(SkipDetector.describe(segs))")
        }
        return out
    }

    func run(out: URL) async throws {
        var rows: [Row] = []
        let malId = await OpenSkips.shared.resolveMalId(anime: anime)
        let old: [Row] = (try? JSONDecoder().decode([Row].self, from: Data(contentsOf: out.appendingPathComponent("skipbench.json")))) ?? []
        var pcm: [String: [Float]] = [:]
        for n in numbers { if let id = ids[n] { pcm[n] = PCM.load(work, id) } }
        var replayed: [String: (segs: [SkipSegment], secs: Double)] = [:]
        if replay { replayed = await self.replayApp(pcm) }
        for (i, n) in numbers.enumerated() where i > 0 && i < numbers.count - 1 {
            guard let t = pcm[n] else { continue }
            let p = pcm[numbers[i - 1]], x = pcm[numbers[i + 1]]
            let d = Double(t.count) / SkipDetector.sampleRate
            var r = old.first { $0.number == n } ?? Row()
            r.number = n; r.id = ids[n] ?? 0; r.duration = d; r.problem = nil
            let started = Date()
            let m1 = replay ? (replayed[n]?.segs ?? []) : Self.method1(t, p, x)
            r.m1 = m1.map(Seg.init)
            r.m1Time = replay ? (replayed[n]?.secs ?? 0) : Date().timeIntervalSince(started)
            r.m1MB = 0
            r.m1Note = ""
            let around = [-2, -1, 1, 2].compactMap { k -> [Float]? in
                guard i + k >= 0, i + k < numbers.count else { return nil }
                return pcm[numbers[i + k]] ?? ids[numbers[i + k]].flatMap { PCM.load(work, $0) }
            }
            r.truth = Truth.make(t, around).map(Seg.init)
            if r.aniskipRaw == nil, let num = Int(n), let malId { r.aniskipRaw = await Self.aniskipRaw(malId, num) }
            if let num = Int(n), r.aniskip.isEmpty, let malId {
                let introEnd = m1.first { $0.kind == .intro && $0.from < 1 }?.to
                r.aniskip = await OpenSkips.shared.fetchAniSkip(malId: malId, epNum: num, epLabel: n, duration: d, introEnd: introEnd).map(Seg.init)
            }
            // 2.
            let s2 = Date()
            let head = PCM.features(t, from: 0, to: min(420, d * 0.45))
            let tailStart = max(d - 240, d * 0.6)
            let tail = PCM.features(t, from: tailStart, to: d)
            let ranges = { (l: [SkipSegment]) in l.map { $0.from...$0.to } }
            if let p {
                let pf = PCM.features(p, from: 0, to: Double(p.count) / SkipDetector.sampleRate)
                let pm = Self.method1(p, nil, t)
                let pl = pf.fileLength
                let rc = Borrowed.clusters(target: head, ref: pf, skipTarget: ranges(m1.filter { $0.atStart }),
                                           skipRef: ranges(pm) + [max(0, pl - 60)...pl])
                r.recap = Borrowed.recap(rc, opening: m1.first { $0.kind == .opening }).map(Seg.init)
            }
            if let x {
                let xf = PCM.features(x, from: 0, to: Double(x.count) / SkipDetector.sampleRate)
                let xm = Self.method1(x, t, nil)
                let xl = xf.fileLength
                let pc = Borrowed.clusters(target: tail, ref: xf, skipTarget: ranges(m1.filter { !$0.atStart }),
                                           skipRef: ranges(xm) + [max(0, xl - 90)...xl])
                r.preview = Borrowed.preview(pc, fileLength: d).map { Seg(kind: "preview", from: $0.from, to: $0.to) }
            }
            if let ed = m1.last(where: { $0.kind == .ending }), d - ed.to >= 8, d - ed.to <= 60 {
                // The splash at the very end (if any) stays apart.
                let end = m1.first { $0.kind == .outro && $0.from > ed.to }?.from ?? d
                r.previewAfterEnding = Seg(kind: "preview", from: ed.to, to: end)
            }
            r.m2Time = Date().timeIntervalSince(s2)
            // 3.
            let s3 = Date()
            let a = Int(min(420, d * 0.45) * SkipDetector.sampleRate)
            let hr = try Sound.classify(Array(t[0..<a]), start: 0, rate: SkipDetector.sampleRate)
            let tr = try Sound.classify(Array(t[Int(tailStart * SkipDetector.sampleRate)...]), start: tailStart, rate: SkipDetector.sampleRate)
            r.saOp = Sound.longestSong(hr).map { Seg(kind: "opening", from: $0.from, to: $0.to) }
            r.saEd = Sound.longestSong(tr, minLength: 40).map { Seg(kind: "ending", from: $0.from, to: $0.to) }
            r.refinedOp = m1.first { $0.kind == .opening }.map {
                Seg(kind: "opening", from: Sound.snap($0.from, rows: hr, rising: true) ?? $0.from, to: Sound.snap($0.to, rows: hr, rising: false) ?? $0.to)
            }
            r.refinedEd = m1.first { $0.kind == .ending }.map {
                Seg(kind: "ending", from: Sound.snap($0.from, rows: tr, rising: true) ?? $0.from, to: Sound.snap($0.to, rows: tr, rising: false) ?? $0.to)
            }
            r.m3Time = Date().timeIntervalSince(s3)
            print("\(n): 1 \(SkipDetector.describe(m1)) | пересказ \(Report.span(r.recap)) анонс \(Report.span(r.preview)) | SA ОП \(Report.span(r.saOp)) ЭД \(Report.span(r.saEd))")
            rows.append(r)
        }
        var o = Opts(); o.team = team; o.cold = cold || !replay
        try Report(rows: rows, opts: o).write(to: out)
    }
}
