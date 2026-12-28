import Accelerate
import AVFoundation
import Foundation
import Network

/// A part of an episode that can be skipped.
struct SkipSegment: Codable, Hashable {
    enum Kind: String, Codable {
        /// The dub studio's short splash at the start of the file.
        case intro
        case opening
        case ending
        /// The dub studio's short splash at the very end.
        case outro
        /// «Previously on»: marked by AniSkip and Anime-Skip only.
        case recap
    }

    let kind: Kind
    let from: Double
    let to: Double
    /// Taken from another release (Kodik of another dub, AniSkip and the
    /// like): it may be cut differently, so it is only offered by a button.
    var hint: Bool? = nil
    /// Where it came from, for the «Пропуски» card: «сайт», «звук»,
    /// «AniSkip»… Not part of what the mark is.
    var source: String? = nil

    static func == (a: SkipSegment, b: SkipSegment) -> Bool {
        a.kind == b.kind && a.from == b.from && a.to == b.to && a.hint == b.hint
    }

    func hash(into h: inout Hasher) {
        h.combine(kind); h.combine(from); h.combine(to); h.combine(hint)
    }

    func from(_ s: String) -> SkipSegment { var c = self; c.source = s; return c }

    var isHint: Bool { hint == true }

    /// A recap is a few minutes at most; longer, the mark is broken.
    nonisolated static func plausible(_ s: SkipSegment) -> Bool {
        s.kind != .recap || (s.to - s.from >= 10 && s.to - s.from <= 8 * 60)
    }
    var asHint: SkipSegment { SkipSegment(kind: kind, from: from, to: to, hint: true, source: source) }

    var title: String {
        switch kind {
        case .intro, .outro: return "Пропустить заставку"
        case .opening: return "Пропустить опенинг"
        case .ending: return "Пропустить эндинг"
        case .recap: return "Пропустить пересказ"
        }
    }

    var atStart: Bool { kind == .intro || kind == .opening || kind == .recap }
}

/// Finds openings, endings and the dub studios' splashes by sound: the same
/// audio repeats in neighbouring episodes of one dub. Only the first and
/// last few minutes of each file are read, in the lowest quality; what was
/// found is kept for the title and dub, so later episodes only look for it.
actor SkipDetector {
    static let shared = SkipDetector()

    // MARK: Tuning

    /// 8 kHz mono is plenty for comparing music.
    nonisolated static let sampleRate: Double = 8000
    /// 0.5 s windows every 0.25 s.
    nonisolated static let window = 4000
    nonisolated static let hop = 2000
    nonisolated static let fftLog2: vDSP_Length = 12
    nonisolated static let fftSize = 4096
    nonisolated static let bands = 32
    nonisolated static let dims = 64
    /// A studio's splash is a few seconds at least: two seconds alike at the
    /// very start are silence or a logo frame, not a splash to skip.
    nonisolated static let shortestSplash: Double = 5
    nonisolated static var frameStep: Double { Double(hop) / sampleRate }

    nonisolated static let headLength: Double = 300
    nonisolated static let headLateStart: Double = 260
    nonisolated static let headLateEnd: Double = 560
    nonisolated static let tailLength: Double = 270

    /// The first 90 s: enough to hear where a known opening starts.
    nonisolated static let quickLength: Double = 90

    enum Part: String { case head, headLate, tail, quick }

    // MARK: State

    private var running: [String: Task<Outcome?, Never>] = [:]
    /// Fixes learnt once more this launch.
    private var relearned: Set<String> = []
    private var problems: [String: String] = [:]

    struct Outcome {
        let segments: [SkipSegment]
        /// False when a neighbour couldn't be read (no network): the result
        /// is used but not kept, so it's looked for again later.
        let complete: Bool
    }
    private var results: [String: [SkipSegment]]
    private var meta: [String: TitleMeta]
    private let network = NWPathMonitor()
    private var expensive = false

    struct TitleMeta: Codable {
        /// How many episodes in a row found nothing in that part; after three
        /// the part isn't compared any more for this title and dub.
        var headEmpty = 0
        var tailEmpty = 0
    }

    /// The search's own version: raise it with every change to how the sound
    /// is searched. What an older one found, learned or read is then looked
    /// for again: results, remembered pieces and tunes, the sound read.
    /// The bases' marks (site, Kodik) stay; downloaded episodes' marks are
    /// found again while there is internet (`SkipsAhead.stale`).
    nonisolated static let algorithm = 6

    /// A result's key: the version of the search that found it goes with it,
    /// here and to the user's other devices.
    nonisolated static func resultKey(_ episode: Int, _ t: Translation) -> String {
        "a\(algorithm):\(episode)-\(teamKey(t))"
    }

    /// Found by this version of the search.
    nonisolated static func isCurrent(_ key: String) -> Bool { key.hasPrefix("a\(algorithm):") }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: support.appendingPathComponent("Skips", isDirectory: true))
        Self.forgetOlderSearch()
        let saved: [String: [SkipSegment]] = Self.loadJSON("skips.json") ?? [:]
        results = saved.filter { Self.isCurrent($0.key) }
        if results.count != saved.count { Self.saveJSON(results, "skips.json") }
        meta = Self.loadJSON("skipmeta.json") ?? [:]
        network.pathUpdateHandler = { path in
            Task { await SkipDetector.shared.setExpensive(path.isExpensive) }
        }
        network.start(queue: DispatchQueue(label: "skip.network"))
    }

    private func setExpensive(_ v: Bool) { expensive = v }

    nonisolated static func teamKey(_ t: Translation) -> String {
        // Kodik's file of a dub is cut apart from AnimeLib's: its own key.
        t.isKodik ? "k\(t.teamId.map(String.init) ?? t.team)-\(t.typeId ?? 0)" : "\(t.teamId ?? 0)-\(t.typeId ?? 0)"
    }

    /// The same dub in the same player in another episode's list.
    nonisolated static func same(as t: Translation, in list: [Translation]) -> Translation? {
        if t.isKodik {
            return list.first { $0.isKodik && OpenSkips.sameDub($0, t) && $0.typeId == t.typeId }
                ?? list.first { $0.isKodik && OpenSkips.sameDub($0, t) }
        }
        return list.first(where: { $0.isNative && $0.teamId == t.teamId && $0.typeId == t.typeId })
            ?? list.first(where: { $0.isNative && $0.teamId == t.teamId && t.teamId != nil })
    }

    /// Found on another device, by the same version of the search.
    func take(_ found: [String: [SkipSegment]]) {
        results.merge(found.filter { Self.isCurrent($0.key) }) { $1 }
        Self.saveJSON(results, "skips.json")
    }

    /// «Пересчитать»: what was found for this episode and dub is looked for anew.
    func forget(episode: Int, translation t: Translation) {
        let key = Self.resultKey(episode, t)
        results[key] = nil
        problems[key] = nil
        Self.saveJSON(results, "skips.json")
    }

    /// A part the user set by hand: its sound is remembered — an opening for
    /// the title in any dub, any part as this dub's piece — and the title's
    /// other episodes in this dub are looked for again with it. Where the
    /// tune isn't heard (another arc's opening), nothing changes.
    /// True when it was heard and kept.
    /// `again`: the episode with the fix is played after a newer search
    /// dropped what was learnt; learnt once more, nothing else is redone.
    @discardableResult
    func learn(fix s: SkipSegment, slug: String, episodes: [Episode], episode: Episode, translation t: Translation,
               again: Bool = false) async -> Bool {
        let titleKey = "\(slug)-\(Self.teamKey(t))"
        let parts: [Part] = s.atStart ? [.head, .headLate] : [.tail]
        if again {
            let key = "\(episode.id)-\(Self.teamKey(t))-\(s.kind.rawValue)"
            guard !relearned.contains(key), parts.allSatisfy({ loadPatterns(titleKey, $0).isEmpty }) else { return false }
            relearned.insert(key)
        }
        for part in parts {
            guard let target = await features(episode: episode, translation: t, part: part).features else { continue }
            let end = target.start + Double(target.count) * Self.frameStep
            guard s.from >= target.start - 1, s.to <= end + 1 else { continue }
            savePatterns(titleKey, part, [s], from: target)
            if s.kind == .opening { learnMelody(slug, s, from: target) }
            for e in episodes where !again && e.id != episode.id {
                let key = Self.resultKey(e.id, t)
                results[key] = nil
                problems[key] = nil
            }
            Self.saveJSON(results, "skips.json")
            log("Пропуски: запомнил \(s.kind.rawValue) по правке (\(Timecode.display(s.from))–\(Timecode.display(s.to))), остальные серии ищу с ним")
            return true
        }
        log("Пропуски: правку \(s.kind.rawValue) не запомнил — звук этого места не прочитался")
        return false
    }

    /// Already found, without any work.
    func cached(episode: Int, translation t: Translation) -> [SkipSegment]? {
        own(Self.resultKey(episode, t))
    }

    /// What was found for this dub. Before 2.56.3 another release's marks
    /// (AniSkip and the like) could stand in for the sound: such a result
    /// is searched again.
    private func own(_ key: String) -> [SkipSegment]? {
        guard let list = results[key] else { return nil }
        guard !list.contains(where: \.isHint) else {
            results[key] = nil
            return nil
        }
        return list
    }

    /// Finds the parts to skip for one episode in one dub. Nil when it
    /// couldn't be checked now (no network, mobile data turned off, an error).
    func segments(slug: String, anime: Anime? = nil, episodes: [Episode], episode: Episode, translation t: Translation,
                  durationHint: Double = 0, onPartial: (@Sendable ([SkipSegment]) -> Void)? = nil) async -> [SkipSegment]? {
        let key = Self.resultKey(episode.id, t)
        if let done = own(key) { return done }
        guard t.isSupported else { return nil }
        // One episode: nothing to compare its sound with. The bases' marks
        // are another release's, never taken for this dub's.
        if episodes.count <= 1 {
            problems[key] = "одна серия — сравнить не с чем"
            return []
        }
        if let task = running[key] { return await task.value?.segments }
        let task = Task<Outcome?, Never> {
            await self.detect(slug: slug, anime: anime, episodes: episodes, episode: episode, translation: t,
                              durationHint: durationHint, onPartial: onPartial)
        }
        running[key] = task
        let found = await task.value
        running[key] = nil
        if let found, found.complete {
            results[key] = found.segments
            Self.saveJSON(results, "skips.json")
            await SyncItems.shared.changed(.skips)
        }
        return found?.segments
    }

    // MARK: Detection

    /// Why the last search for this episode and dub found nothing, for the player.
    func problem(episode: Int, translation t: Translation) -> String? {
        problems[Self.resultKey(episode, t)]
    }

    private func detect(slug: String, anime: Anime?, episodes: [Episode], episode: Episode, translation t: Translation,
                        durationHint: Double, onPartial: (@Sendable ([SkipSegment]) -> Void)? = nil) async -> Outcome? {
        let started = Date()
        let key = Self.resultKey(episode.id, t)
        problems[key] = nil
        let titleKey = "\(slug)-\(Self.teamKey(t))"
        var info = meta[titleKey] ?? TitleMeta()
        var found: [SkipSegment] = []
        var complete = true
        var traffic: Int64 = 0
        var fileDuration = durationHint
        log("Пропуски: ищу в серии \(episode.number) (\(t.team))")
        func hasFullOpening(_ list: [SkipSegment]) -> Bool {
            list.contains { $0.kind == .opening && ($0.to - $0.from) >= 55 }
        }
        func mergeIntoFound(_ segs: [SkipSegment]) {
            var merged = found
            // What has no source was heard in this dub's sound.
            for s in segs.map({ $0.source == nil ? $0.from("звук") : $0 }) {
                let overlaps = merged.contains { min($0.to, s.to) - max($0.from, s.from) > 5 }
                if !overlaps { merged.append(s) }
            }
            found = Self.merge(merged)
        }
        // 0. A known opening of this title (any dub), by the first 1.5 min only.
        var quick: SkipSegment?
        let melodies = loadMelodies(slug)
        if !melodies.isEmpty {
            let read = await features(episode: episode, translation: t, part: .quick)
            traffic += read.traffic
            if let q = read.features {
                if q.fileLength > 0 { fileDuration = q.fileLength }
                if let hit = Self.findMelody(melodies, in: q) {
                    quick = hit.segment
                    log("Пропуски: знакомый опенинг \(Self.describe([hit.segment])) за \(String(format: "%.1f", Date().timeIntervalSince(started))) с\(hit.endHeard ? "" : ", конец уточню по звуку")")
                    mergeIntoFound([hit.segment])
                    onPartial?(found)
                } else {
                    log("Пропуски: знакомых опенингов (\(melodies.count)) в первых 1,5 мин нет")
                }
            }
        }
        // Everything the parts below need is read at once, not one after
        // another: this episode's end, and the neighbours' sound where past
        // episodes taught nothing (their start first, then their end).
        let needHeads = quick != nil || loadPatterns(titleKey, .head).isEmpty
        let needTails = loadPatterns(titleKey, .tail).isEmpty
        let ahead = [
            Task { _ = await self.features(episode: episode, translation: t, part: .tail) },
            Task {
                if needHeads { _ = await self.references(episodes: episodes, episode: episode, translation: t, part: .head) }
                if needTails { _ = await self.references(episodes: episodes, episode: episode, translation: t, part: .tail) }
            },
        ]
        defer { ahead.forEach { $0.cancel() } }
        for part in [Part.head, .headLate, .tail] {
            if quick != nil && part == .headLate { continue }
            if part == .headLate {
                // The late window only when the start had no whole opening.
                // The bases' marks are another release's: they never stand
                // in for this dub's sound.
                if hasFullOpening(found) || fileDuration < 900 { continue }
            }
            let name: String = switch part {
            case .head: "начало"
            case .headLate: "начало (4:20–9:20)"
            case .tail: "конец"
            case .quick: "первые 1,5 мин"
            }
            let patterns = loadPatterns(titleKey, part)
            let read = await features(episode: episode, translation: t, part: part)
            traffic += read.traffic
            guard var target = read.features else {
                if part == .headLate { continue }
                if quick != nil && part == .head {
                    // The known opening stays as heard so far: looked for again later.
                    complete = false
                    continue
                }
                problems[key] = read.problem ?? "звук не прочитался"
                log("Пропуски: серия \(episode.number), \(name): \(read.problem ?? "звук не прочитался"), бросаю")
                return nil
            }
            if target.fileLength > 0 { fileDuration = target.fileLength }
            // The late window goes on from the start's: an opening at 4:14
            // is heard whole, not cut at 5:00.
            if part == .headLate, let head = await features(episode: episode, translation: t, part: .head).features {
                target = Self.joined(head, target)
            }

            // 0b. After a known opening: its end by this episode's own sound,
            // and the recap the neighbours share right after it.
            if let q = quick, part == .head {
                if let exact = Self.findMelody(melodies, in: target), exact.endHeard, exact.segment != q {
                    found.removeAll { $0 == q }
                    mergeIntoFound([exact.segment])
                    log("Пропуски: конец знакомого опенинга по звуку: \(Self.describe([exact.segment]))")
                }
                let near = await references(episodes: episodes, episode: episode, translation: t, part: .head)
                traffic += near.traffic
                if near.failed { complete = false }
                var notes: [String] = []
                let recap = Self.pieces(target, near.refs.map(\.features), part: .head, notes: &notes).filter { $0.kind == .recap }
                if !recap.isEmpty {
                    log("Пропуски: пересказ после опенинга: \(Self.describe(recap))")
                    mergeIntoFound(recap)
                }
                onPartial?(found.sorted { $0.from < $1.from })
                continue
            }

            // 1. What earlier episodes of this dub found.
            // A new opening (or ending) mid-season: compared again.
            let main: SkipSegment.Kind = part == .tail ? .ending : .opening
            if !patterns.isEmpty {
                let hits = Self.matchPatterns(patterns, in: target)
                let mainFound = hits.contains { $0.kind == main }
                if !hits.isEmpty && mainFound {
                    log("Пропуски: \(name) узнал по прошлым сериям: \(Self.describe(hits))")
                    mergeIntoFound(hits)
                    if part != .tail, !found.isEmpty {
                        onPartial?(found.sorted { $0.from < $1.from })
                    }
                    continue
                }
                log("Пропуски: \(name) не похоже на прошлые серии, сравниваю с соседними")
            }
            // 2. Compare with the neighbours.
            var near = await references(episodes: episodes, episode: episode, translation: t, part: part)
            traffic += near.traffic
            if part == .headLate {
                // Their openings may stand anywhere from the start to 9:20
                // (One Piece: 0:15 in one episode, 5:05 in the next).
                let heads = await references(episodes: episodes, episode: episode, translation: t, part: .head)
                traffic += heads.traffic
                near.refs = near.refs.map { late in
                    heads.refs.first { $0.number == late.number }
                        .map { Reference(number: late.number, features: Self.joined($0.features, late.features)) } ?? late
                }
            }
            if near.failed { complete = false }
            if near.refs.isEmpty {
                let why = near.failed ? "соседние серии не прочитались" : "у соседних серий нет этой озвучки"
                log("Пропуски: \(name): \(why)")
                if problems[key] == nil { problems[key] = why }
                continue
            }
            var notes: [String] = []
            let pieces = Self.pieces(target, near.refs.map(\.features), part: part, notes: &notes)
            var segs = Self.merge(pieces)
            if part == .tail, !segs.contains(where: { $0.kind == .ending }) {
                let heads = await references(episodes: episodes, episode: episode, translation: t, part: .head)
                traffic += heads.traffic
                var crossNotes: [String] = []
                let cross = Self.compare(target, heads.refs.map(\.features), part: .tail, notes: &crossNotes).filter { $0.kind == .ending }
                if !cross.isEmpty {
                    log("Пропуски: конец: песня из начала соседних серий \(Self.describe(cross))")
                    segs = Self.merge(segs + cross)
                }
            }
            for (i, note) in notes.enumerated() where i < near.refs.count {
                log("Пропуски: \(name), с серией \(near.refs[i].number): \(note)")
            }
            if segs.isEmpty {
                if part == .head { info.headEmpty += 1 } else if part == .tail { info.tailEmpty += 1 }
                log("Пропуски: \(name): общего звука с соседними сериями нет")
            } else {
                if part == .head { info.headEmpty = 0 } else if part == .tail { info.tailEmpty = 0 }
                savePatterns(titleKey, part, segs, from: target)
                if part != .tail, let op = Self.tune(segs, pieces: pieces) {
                    learnMelody(slug, op, from: target)
                }
                if part == .headLate {
                    // The whole opening in place of the piece the start's window had.
                    found.removeAll { f in
                        segs.contains { s in
                            s.kind == f.kind && min(s.to, f.to) - max(s.from, f.from) > 5 && s.to - s.from > f.to - f.from
                        }
                    }
                }
                mergeIntoFound(segs)
                if part != .tail, !found.isEmpty {
                    onPartial?(found.sorted { $0.from < $1.from })
                }
            }
        }
        meta[titleKey] = info
        Self.saveJSON(meta, "skipmeta.json")
        if found.isEmpty, problems[key] == nil { problems[key] = "общего звука с соседними сериями нет" }
        let mb = String(format: "%.1f", Double(traffic) / 1_048_576)
        log("Пропуски по звуку, серия \(episode.number) (\(t.team)): \(found.isEmpty ? "ничего" : Self.describe(found)); \(String(format: "%.1f", Date().timeIntervalSince(started))) с, скачано \(mb) МБ")
        return Outcome(segments: found.sorted { $0.from < $1.from }, complete: complete)
    }

    nonisolated static func describe(_ list: [SkipSegment]) -> String {
        list.sorted { $0.from < $1.from }.map { s in
            let name: String
            switch s.kind {
            case .intro: name = "заставка"
            case .opening: name = "опенинг"
            case .ending: name = "эндинг"
            case .outro: name = "заставка в конце"
            case .recap: name = "пересказ"
            }
            return "\(name) \(Timecode.display(s.from))–\(Timecode.display(s.to))\(s.isHint ? " (подсказка)" : "")"
        }.joined(separator: ", ")
    }

    struct Reference {
        let number: String
        let features: Features
    }

    /// The start (0–5:00) and the late window (4:20–9:20) as one, with the
    /// late window's rows after the start's end.
    nonisolated static func joined(_ head: Features, _ late: Features) -> Features {
        guard head.count > 0 else { return late }
        let end = head.time(head.count - 1)
        let from = max(0, Int(((end - late.start) / frameStep).rounded(.down)))
        let more = late.rows(from, late.count)
        guard more.count > 0 else { return head }
        return Features(start: head.start, fileLength: head.fileLength, count: head.count + more.count, data: head.data + more.data)
    }

    /// Up to two neighbouring episodes in the same dub, read at the same time.
    private func references(episodes: [Episode], episode: Episode, translation t: Translation, part: Part) async -> (refs: [Reference], failed: Bool, traffic: Int64) {
        let found = await neighbours(episodes: episodes, episode: episode, translation: t)
        let candidates = found.list
        // Both at once: Kodik gives each piece slowly, not each line.
        let reads = await withTaskGroup(of: (Int, Read).self) { group in
            for (n, c) in candidates.enumerated() {
                group.addTask { (n, await self.features(episode: c.ep, translation: c.same, part: part)) }
            }
            var all: [Int: Read] = [:]
            for await (n, read) in group { all[n] = read }
            return all
        }
        var refs: [Reference] = []
        var traffic: Int64 = 0
        var failed = found.failed
        for (n, c) in candidates.enumerated() {
            guard let read = reads[n] else { continue }
            traffic += read.traffic
            if let f = read.features { refs.append(Reference(number: c.ep.number, features: f)) } else { failed = true }
        }
        return (refs, failed && refs.count < 2, traffic)
    }

    /// The two nearest episodes that have this dub (before, after, then
    /// further out). The phone is looked at first; the site is asked for
    /// two at a time.
    private func neighbours(episodes: [Episode], episode: Episode, translation t: Translation) async -> (list: [(ep: Episode, same: Translation)], failed: Bool) {
        // Looked up once per search: the parts read at the same time share it.
        let key = Self.resultKey(episode.id, t)
        if let known = nearby[key], Date().timeIntervalSince(known.at) < 600 { return await known.task.value }
        let task = Task { await self.lookUpNeighbours(episodes: episodes, episode: episode, translation: t) }
        nearby[key] = (task, Date())
        let found = await task.value
        if found.failed { nearby[key] = nil }
        return found
    }

    private var nearby: [String: (task: Task<(list: [(ep: Episode, same: Translation)], failed: Bool), Never>, at: Date)] = [:]

    private func lookUpNeighbours(episodes: [Episode], episode: Episode, translation t: Translation) async -> (list: [(ep: Episode, same: Translation)], failed: Bool) {
        guard let i = episodes.firstIndex(where: { $0.id == episode.id }) else { return ([], false) }
        var order: [Int] = []
        for d in [-1, 1, -2, 2, -3, 3] where i + d >= 0 && i + d < episodes.count { order.append(i + d) }
        var found: [Int: Translation] = [:]
        var failed = false
        var asked = 0
        while asked < order.count, found.count < 2, !Task.isCancelled {
            let batch = Array(order[asked..<min(order.count, asked + 2 - found.count)])
            asked += batch.count
            let answers = await withTaskGroup(of: (Int, Translation?, Bool).self) { group in
                for j in batch {
                    let ep = episodes[j]
                    group.addTask {
                        // On the phone in this dub: the site isn't asked.
                        let here = await MainActor.run {
                            [DownloadManager.shared.local(ep.id)?.translation, SmartCache.shared.onPhone(ep.id)?.translation].compactMap { $0 }
                        }
                        if let same = Self.same(as: t, in: here) { return (j, same, false) }
                        guard let r = try? await SitePriority.background({ try await API.shared.episode(ep.id) }) else {
                            return (j, nil, true)
                        }
                        return (j, Self.same(as: t, in: r.translations), false)
                    }
                }
                var all: [(Int, Translation?, Bool)] = []
                for await a in group { all.append(a) }
                return all
            }
            for (j, same, bad) in answers {
                if bad { failed = true }
                if let same { found[j] = same }
            }
        }
        // Nearest first, as before.
        let list = order.compactMap { j in found[j].map { (ep: episodes[j], same: $0) } }.prefix(2)
        return (Array(list), failed)
    }

    // MARK: Audio

    struct Read {
        var features: Features?
        var problem: String?
        var traffic: Int64 = 0
    }

    /// File indexes of the last episodes read (the start and the end of one
    /// episode share it).
    private var indexes: [URL: Mp4Audio.Index] = [:]

    private var reading: [String: Task<Read, Never>] = [:]

    /// Sound coming from the server, by episode.
    private var fromServer: [Int: [UUID: Task<Read, Never>]] = [:]

    /// An episode's whole file came to the phone (the cache or «Скачанное»):
    /// its sound still on the way from the server is read from the file
    /// instead. Kodik's server gave it in minutes, behind the video.
    func onPhone(_ episode: Int) {
        guard let reads = fromServer[episode], !reads.isEmpty else { return }
        log("Пропуски: файл серии уже на телефоне, звук беру из него")
        reads.values.forEach { $0.cancel() }
    }

    /// The episode's whole file on the phone in this dub, if there is one.
    private func localFile(_ episode: Episode, _ t: Translation) async -> URL? {
        await MainActor.run {
            func same(_ d: Translation) -> Bool {
                d.isKodik == t.isKodik && d.teamId == t.teamId && d.typeId == t.typeId
            }
            if let d = DownloadManager.shared.local(episode.id), same(d.translation) { return DownloadManager.shared.fileURL(d) }
            // Or the cache of «Умное воспроизведение».
            if let c = SmartCache.shared.onPhone(episode.id), same(c.translation) { return SmartCache.shared.wholeFile(episode.id) }
            return nil
        }
    }

    /// Sound features of the first or last minutes of an episode. Two
    /// searches that need the same minutes read them once.
    private func features(episode: Episode, translation t: Translation, part: Part) async -> Read {
        let key = "\(episode.id)-\(Self.teamKey(t))-\(part.rawValue)"
        if let task = reading[key] {
            var read = await task.value
            read.traffic = 0
            return read
        }
        let task = Task { await self.readFeatures(episode: episode, translation: t, part: part) }
        reading[key] = task
        let read = await task.value
        reading[key] = nil
        return read
    }

    /// From the cache, the downloaded file or the server (sound only, no video).
    private func readFeatures(episode: Episode, translation t: Translation, part: Part) async -> Read {
        let name: String = switch part {
        case .head: "начало"
        case .headLate: "начало (4:20–9:20)"
        case .tail: "конец"
        case .quick: "первые 1,5 мин"
        }
        let cacheName = "\(episode.id)-\(Self.teamKey(t))-\(part.rawValue).bin"
        if let f = Features.load(Self.cacheFolder.appendingPathComponent(cacheName)) { return Read(features: f) }
        if part == .quick, let head = Features.load(Self.cacheFolder.appendingPathComponent(
            "\(episode.id)-\(Self.teamKey(t))-\(Part.head.rawValue).bin")) {
            return Read(features: head.rows(0, Int(Self.quickLength / Self.frameStep)))
        }

        var local = await localFile(episode, t)
        let started = Date()
        do {
            var got: Features?
            var traffic: Int64 = 0
            if local == nil {
                let id = UUID()
                let net = Task { await self.readFromServer(episode: episode, translation: t, part: part, name: name, started: started) }
                fromServer[episode.id, default: [:]][id] = net
                let read = await net.value
                fromServer[episode.id]?[id] = nil
                if fromServer[episode.id]?.isEmpty == true { fromServer[episode.id] = nil }
                // Its file came while the server was slow: read from it.
                if net.isCancelled, let now = await localFile(episode, t) {
                    local = now
                } else {
                    guard read.features != nil else { return read }
                    got = read.features
                    traffic = read.traffic
                }
            }
            if let local {
                got = try await Self.readLocal(local, part: part)
                log("Пропуски: серия \(episode.number), \(name): звук из файла на телефоне за \(String(format: "%.1f", Date().timeIntervalSince(started))) с")
            }
            guard let f = got, f.count > 40 else { return Read(problem: "звука слишком мало", traffic: traffic) }
            f.save(Self.cacheFolder.appendingPathComponent(cacheName))
            return Read(features: f, traffic: traffic)
        } catch {
            let why = errorText(error)
            log("Пропуски: серия \(episode.number), \(name) не прочитался: \(why)")
            return Read(problem: "звук не прочитался: \(why)")
        }
    }

    /// Sound of one part from the server, without the video. Stops when
    /// the task is cancelled (the file came to the phone meanwhile).
    private func readFromServer(episode: Episode, translation t: Translation, part: Part, name: String, started: Date) async -> Read {
        var traffic: Int64 = 0
        do {
            if expensive && !Prefs.detectSkipsCellular {
                return Read(problem: "мобильный интернет: поиск по нему выключен в настройках")
            }
            let quality: Int
            let urls: [URL]
            if t.isKodik, let s = StreamCache.address(episode: episode.id, translation: t.id) {
                // On screen: the file the player streams, no second download.
                // Kodik's only: AnimeLib's server gives the smallest file in
                // seconds, the one on screen (1080p) took 25–40 s.
                quality = s.quality
                urls = [s.url]
            } else if t.isKodik {
                // Kodik's stream is one whole mp4 behind: its sound is read the same way.
                guard let k = await DownloadManager.source(t, quality: 360) else { return Read(problem: "Kodik не дал видео") }
                quality = k.quality
                urls = k.urls
            } else {
                guard let q = t.qualities.last else { return Read(problem: "у серии нет видео") }
                quality = q.quality
                urls = await API.shared.videoURLs(t, q)
            }
            guard !urls.isEmpty else { return Read(problem: "нет адреса видео") }
            let preferred = await VideoWarmup.shared.preferred(urls)
            let ordered = preferred.map { p in [p] + urls.filter { $0 != p } } ?? urls
            let headers = ["Referer": Prefs.site + "/", "User-Agent": Config.userAgent]

            var readFeatures: Features?
            var lastError: Error?
            var lastProblem: String?
            var chosenURL: URL?
            var usedRanges = 0
            for url in ordered {
                if Task.isCancelled { break }
                do {
                    var index = indexes[url]
                    if index == nil {
                        await SmartCache.shared.playerFirst()
                        let made = try await Mp4Audio.index(url, headers: headers)
                        traffic += made.fetched
                        if indexes.count > 4 { indexes.removeAll() }
                        indexes[url] = made
                        index = made
                    }
                    guard let index else { continue }
                    guard let r = Self.range(duration: index.duration, part: part) else {
                        lastProblem = "серия слишком короткая"
                        break
                    }
                    // Kodik: 260 small requests took 45 s for 1.5 min of sound.
                    let piece = try await Mp4Audio.piece(index, from: r.start.seconds, to: r.end.seconds, headers: headers,
                                                         limit: t.isKodik ? 16 : 32,
                                                         turn: { await SmartCache.shared.playerFirst() })
                    defer { try? FileManager.default.removeItem(at: piece.file) }
                    traffic += piece.fetched
                    usedRanges = piece.ranges
                    let samples = try await Self.pcm(AVURLAsset(url: piece.file), range: r)
                    readFeatures = Self.makeFeatures(samples, start: r.start.seconds, fileLength: index.duration)
                    chosenURL = url
                    break
                } catch {
                    indexes.removeValue(forKey: url)
                    lastError = error
                }
            }
            if let lastProblem {
                return Read(problem: lastProblem, traffic: traffic)
            }
            guard let built = readFeatures, let chosenURL else {
                if let lastError { throw lastError }
                return Read(problem: "звук не прочитался", traffic: traffic)
            }
            let mb = String(format: "%.1f", Double(traffic) / 1_048_576)
            log("Пропуски: серия \(episode.number), \(name): звук с \(chosenURL.host ?? "сервера") (\(quality)p), \(mb) МБ, \(usedRanges) частей, \(String(format: "%.1f", Date().timeIntervalSince(started))) с")
            return Read(features: built, traffic: traffic)
        } catch {
            if Task.isCancelled { return Read(problem: "звук не прочитался", traffic: traffic) }
            let why = errorText(error)
            log("Пропуски: серия \(episode.number), \(name) не прочитался: \(why)")
            return Read(problem: "звук не прочитался: \(why)", traffic: traffic)
        }
    }

    struct ReadError: LocalizedError {
        let errorDescription: String?
    }

    nonisolated static func range(duration d: Double, part: Part) -> CMTimeRange? {
        guard d > 240 else { return nil }
        let start: Double
        let length: Double
        switch part {
        case .head:
            start = 0
            length = min(headLength, d * 0.4)
        case .quick:
            start = 0
            length = min(quickLength, d * 0.4)
        case .headLate:
            guard d >= 900 else { return nil }
            start = headLateStart
            length = min(headLateEnd, d * 0.55) - headLateStart
            guard length >= 60 else { return nil }
        case .tail:
            length = min(tailLength, d * 0.35)
            start = d - length
        }
        return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                           duration: CMTime(seconds: length, preferredTimescale: 600))
    }

    nonisolated static func readLocal(_ file: URL, part: Part) async throws -> Features {
        let asset = AVURLAsset(url: file)
        let d = try await asset.load(.duration).seconds
        guard let r = range(duration: d, part: part) else { throw ReadError(errorDescription: "серия слишком короткая") }
        let samples = try await pcm(asset, range: r)
        return makeFeatures(samples, start: r.start.seconds, fileLength: d)
    }

    /// The sound as 8 kHz mono floats.
    nonisolated static func pcm(_ asset: AVURLAsset, range: CMTimeRange?) async throws -> [Float] {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ReadError(errorDescription: "нет звуковой дорожки")
        }
        let reader = try AVAssetReader(asset: asset)
        if let range { reader.timeRange = range }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw ReadError(errorDescription: reader.error?.localizedDescription ?? "звук не читается")
        }
        var samples: [Float] = []
        samples.reserveCapacity(Int(sampleRate * headLength))
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let count = bytes / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            var chunk = [Float](repeating: 0, count: count)
            let status = chunk.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: base)
            }
            if status == noErr { samples.append(contentsOf: chunk) }
        }
        if reader.status == .failed {
            throw ReadError(errorDescription: reader.error?.localizedDescription ?? "звук не читается")
        }
        return samples
    }

    // MARK: Features

    /// One row per 0.25 s: the shape of the spectrum (32 bands from 80 to
    /// 3400 Hz, loudness removed) and how it changes. Quiet rows are zero,
    /// so silence never counts as a match.
    struct Features {
        /// Time of row 0 in the file.
        let start: Double
        /// Length of the whole file.
        let fileLength: Double
        let count: Int
        /// count × dims, row after row.
        let data: [Float]

        func time(_ row: Int) -> Double { start + Double(row) * SkipDetector.frameStep + SkipDetector.frameStep }

        func rows(_ from: Int, _ to: Int) -> Features {
            let a = max(0, from)
            let b = min(count, to)
            let d = SkipDetector.dims
            return Features(start: time(a) - SkipDetector.frameStep, fileLength: fileLength, count: max(0, b - a),
                            data: b > a ? Array(data[(a * d)..<(b * d)]) : [])
        }

        func save(_ url: URL) {
            var out = Data()
            var s = start
            var l = fileLength
            var c = Int64(count)
            withUnsafeBytes(of: &s) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &l) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &c) { out.append(contentsOf: $0) }
            data.withUnsafeBytes { out.append(contentsOf: $0) }
            try? out.write(to: url, options: .atomic)
        }

        static func load(_ url: URL) -> Features? {
            guard let raw = try? Data(contentsOf: url), raw.count >= 24 else { return nil }
            let s = raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: Double.self) }
            let l = raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: Double.self) }
            let c = Int(raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: Int64.self) })
            let floats = (raw.count - 24) / MemoryLayout<Float>.size
            guard c >= 0, floats == c * SkipDetector.dims else { return nil }
            var data = [Float](repeating: 0, count: floats)
            _ = data.withUnsafeMutableBytes { raw.copyBytes(to: $0, from: 24..<raw.count) }
            return Features(start: s, fileLength: l, count: c, data: data)
        }
    }

    /// Triangular mel filters, bands × fftSize/2.
    nonisolated static let melFilters: [Float] = {
        let half = fftSize / 2
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        func hz(_ m: Double) -> Double { 700 * (pow(10, m / 2595) - 1) }
        let lo = mel(80)
        let hi = mel(3400)
        var edges: [Double] = []
        for i in 0...(bands + 1) { edges.append(hz(lo + (hi - lo) * Double(i) / Double(bands + 1))) }
        let binHz = sampleRate / Double(fftSize)
        var w = [Float](repeating: 0, count: bands * half)
        for b in 0..<bands {
            let left = edges[b]
            let center = edges[b + 1]
            let right = edges[b + 2]
            for k in 1..<half {
                let f = Double(k) * binHz
                var v = 0.0
                if f > left && f <= center { v = (f - left) / (center - left) }
                else if f > center && f < right { v = (right - f) / (right - center) }
                if v > 0 { w[b * half + k] = Float(v) }
            }
        }
        return w
    }()

    nonisolated static func makeFeatures(_ samples: [Float], start: Double, fileLength: Double) -> Features {
        let n = fftSize
        let half = n / 2
        let frames = samples.count >= window ? (samples.count - window) / hop + 1 : 0
        guard frames > 8, let setup = vDSP_create_fftsetup(fftLog2, FFTRadix(kFFTRadix2)) else {
            return Features(start: start, fileLength: fileLength, count: 0, data: [])
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var hann = [Float](repeating: 0, count: window)
        vDSP_hann_window(&hann, vDSP_Length(window), Int32(vDSP_HANN_NORM))

        var logMel = [Float](repeating: 0, count: frames * bands)
        var energy = [Float](repeating: 0, count: frames)
        var buf = [Float](repeating: 0, count: n)
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var power = [Float](repeating: 0, count: half)
        var melRow = [Float](repeating: 0, count: bands)
        let filters = melFilters

        for f in 0..<frames {
            let offset = f * hop
            samples.withUnsafeBufferPointer { sp in
                vDSP_vmul(sp.baseAddress! + offset, 1, hann, 1, &buf, 1, vDSP_Length(window))
            }
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    buf.withUnsafeBufferPointer { bp in
                        bp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                            vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, fftLog2, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
                }
            }
            power[0] = 0
            // melRow (bands × 1) = filters (bands × half) · power (half × 1)
            vDSP_mmul(filters, 1, power, 1, &melRow, 1, vDSP_Length(bands), 1, vDSP_Length(half))
            var total: Float = 0
            vDSP_sve(melRow, 1, &total, vDSP_Length(bands))
            energy[f] = log10(total + 1e-6)
            for b in 0..<bands { logMel[f * bands + b] = log10(melRow[b] + 1e-6) }
        }

        // Quiet rows: far below the loud part of this clip.
        let sorted = energy.sorted()
        let loud = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))]
        let quiet = energy.map { $0 < loud - 4 }

        // Loudness out: each row minus its own mean.
        for f in 0..<frames {
            var mean: Float = 0
            vDSP_meanv(Array(logMel[(f * bands)..<((f + 1) * bands)]), 1, &mean, vDSP_Length(bands))
            for b in 0..<bands { logMel[f * bands + b] -= mean }
        }
        // Each band centred and scaled over the clip (quiet rows left out).
        for b in 0..<bands {
            var sum: Float = 0
            var sq: Float = 0
            var used: Float = 0
            for f in 0..<frames where !quiet[f] {
                let v = logMel[f * bands + b]
                sum += v
                sq += v * v
                used += 1
            }
            guard used > 1 else { continue }
            let mean = sum / used
            let sd = max(0.05, max(0, sq / used - mean * mean).squareRoot())
            for f in 0..<frames { logMel[f * bands + b] = (logMel[f * bands + b] - mean) / sd }
        }

        var data = [Float](repeating: 0, count: frames * dims)
        for f in 0..<frames where !quiet[f] {
            let prev = max(0, f - 1)
            let next = min(frames - 1, f + 1)
            var row = [Float](repeating: 0, count: dims)
            for b in 0..<bands {
                row[b] = logMel[f * bands + b]
                row[bands + b] = 0.5 * (logMel[next * bands + b] - logMel[prev * bands + b])
            }
            var norm: Float = 0
            vDSP_svesq(row, 1, &norm, vDSP_Length(dims))
            norm = norm.squareRoot()
            guard norm > 1e-4 else { continue }
            for d in 0..<dims { data[f * dims + d] = row[d] / norm }
        }
        return Features(start: start, fileLength: fileLength, count: frames, data: data)
    }

    // MARK: Matching

    struct Run {
        /// Rows in the first clip, inclusive.
        let aFrom: Int
        let aTo: Int
        /// The same in the second clip.
        let bFrom: Int
        let bTo: Int
        let score: Float
        var length: Int { aTo - aFrom + 1 }
    }

    /// Stretches where both clips sound the same, as diagonal lines in the
    /// similarity of every row of `a` to every row of `b`.
    /// How alike every row of `a` is to every row of `b` (na × nb).
    nonisolated static func similarity(_ a: Features, _ b: Features) -> [Float] {
        let na = a.count
        let nb = b.count
        guard na > 0, nb > 0 else { return [] }
        // sim (na × nb) = a (na × dims) · bᵀ (dims × nb)
        var bt = [Float](repeating: 0, count: dims * nb)
        vDSP_mtrans(b.data, 1, &bt, 1, vDSP_Length(dims), vDSP_Length(nb))
        var sim = [Float](repeating: 0, count: na * nb)
        vDSP_mmul(a.data, 1, bt, 1, &sim, 1, vDSP_Length(na), vDSP_Length(nb), vDSP_Length(dims))
        return sim
    }

    nonisolated static func runs(_ a: Features, _ b: Features, minRows: Int, threshold: Float = 0.7) -> [Run] {
        runs(similarity(a, b), na: a.count, nb: b.count, minRows: minRows, threshold: threshold)
    }

    /// Short stretches that sound almost the same (a studio's splash):
    /// strict, on rows smoothed over 0.75 s.
    nonisolated static func runs(_ sim: [Float], na: Int, nb: Int, minRows: Int, threshold: Float = 0.7) -> [Run] {
        guard na > 0, nb > 0, sim.count == na * nb else { return [] }
        let gapAllowed = 4
        var found: [Run] = []
        for k in -(na - 1)...(nb - 1) {
            let i0 = max(0, -k)
            let i1 = min(na - 1, nb - 1 - k)
            guard i1 - i0 + 1 >= minRows else { continue }
            var runStart = -1
            var lastGood = -1
            var sum: Float = 0
            var good = 0
            func close() {
                if runStart >= 0, lastGood - runStart + 1 >= minRows {
                    found.append(Run(aFrom: runStart, aTo: lastGood, bFrom: runStart + k, bTo: lastGood + k,
                                     score: sum / Float(max(1, good))))
                }
                runStart = -1
                sum = 0
                good = 0
            }
            for i in i0...i1 {
                // Smoothed along the line over three rows.
                var v = sim[i * nb + i + k]
                var parts: Float = 1
                if i > i0 { v += sim[(i - 1) * nb + i - 1 + k]; parts += 1 }
                if i < i1 { v += sim[(i + 1) * nb + i + 1 + k]; parts += 1 }
                v /= parts
                if v >= threshold {
                    if runStart < 0 { runStart = i }
                    lastGood = i
                    sum += v
                    good += 1
                } else if runStart >= 0 && i - lastGood > gapAllowed {
                    close()
                }
            }
            close()
        }
        return found
    }

    /// Long shared stretches (an opening, an ending): judged on 2 s
    /// averages, so a voice over the music or a few seconds that differ don't
    /// cut them, then the ends are moved out to where the sound still matches.
    nonisolated static func longRuns(_ sim: [Float], na: Int, nb: Int, minRows: Int) -> [Run] {
        guard na > 0, nb > 0, sim.count == na * nb else { return [] }
        let radius = 4          // ±1 s
        let threshold: Float = 0.45
        let gapAllowed = 16     // 4 s
        let edgeThreshold: Float = 0.35
        let reach = 16          // the ends move up to 4 s out
        var found: [Run] = []
        for k in -(na - 1)...(nb - 1) {
            let i0 = max(0, -k)
            let i1 = min(na - 1, nb - 1 - k)
            let n = i1 - i0 + 1
            guard n >= minRows else { continue }
            var d = [Float](repeating: 0, count: n)
            for j in 0..<n { d[j] = sim[(i0 + j) * nb + i0 + j + k] }
            var prefix = [Float](repeating: 0, count: n + 1)
            for j in 0..<n { prefix[j + 1] = prefix[j] + d[j] }
            func mean(_ a: Int, _ b: Int) -> Float {
                let lo = max(0, a)
                let hi = min(n - 1, b)
                guard hi >= lo else { return 0 }
                return (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
            }
            var start = -1
            var last = -1
            func close() {
                defer { start = -1 }
                guard start >= 0 else { return }
                // The ends, on finer steps.
                var a = start
                var j = start - 1
                while j >= 0, start - j <= reach {
                    if mean(j - 1, j + 1) >= edgeThreshold { a = j }
                    j -= 1
                }
                var trimmed = 0
                while a < last, mean(a - 1, a + 1) < edgeThreshold, trimmed < 6 { a += 1; trimmed += 1 }
                var b = last
                j = last + 1
                while j < n, j - last <= reach {
                    if mean(j - 1, j + 1) >= edgeThreshold { b = j }
                    j += 1
                }
                trimmed = 0
                while b > a, mean(b - 1, b + 1) < edgeThreshold, trimmed < 6 { b -= 1; trimmed += 1 }
                // Pieces from 6 s: a longer voice over the music splits a
                // stretch, and the pieces are joined below.
                guard b - a + 1 >= min(minRows, 24) else { return }
                found.append(Run(aFrom: i0 + a, aTo: i0 + b, bFrom: i0 + a + k, bTo: i0 + b + k, score: mean(a, b)))
            }
            for j in 0..<n {
                if mean(j - radius, j + radius) >= threshold {
                    if start < 0 { start = j }
                    last = j
                } else if start >= 0, j - last > gapAllowed {
                    close()
                }
            }
            close()
        }
        // Pieces of one line up to 20 s apart become one stretch (voice-over over OP).
        var joined: [Run] = []
        for r in found.sorted(by: { ($0.bFrom - $0.aFrom, $0.aFrom) < ($1.bFrom - $1.aFrom, $1.aFrom) }) {
            if let p = joined.last, abs((p.bFrom - p.aFrom) - (r.bFrom - r.aFrom)) <= 1,
               r.aFrom >= p.aTo, r.aFrom - p.aTo <= 80 {
                let score = (p.score * Float(p.length) + r.score * Float(r.length)) / Float(p.length + r.length)
                joined[joined.count - 1] = Run(aFrom: p.aFrom, aTo: r.aTo, bFrom: p.bFrom, bTo: p.bFrom + (r.aTo - p.aFrom), score: score)
            } else {
                joined.append(r)
            }
        }
        // One line can be found on neighbouring diagonals too: keep the best
        // of those that cover the same time.
        var kept: [Run] = []
        for r in joined.filter({ $0.length >= minRows }).sorted(by: { Float($0.length) * $0.score > Float($1.length) * $1.score }) {
            let clash = kept.contains { k in
                min(k.aTo, r.aTo) - max(k.aFrom, r.aFrom) > r.length / 2
            }
            if !clash { kept.append(r) }
        }
        return kept
    }

    nonisolated static func trimEdges(_ sim: [Float], nb: Int, _ r: Run, strict: Float = 0.7) -> Run {
        let k = r.bFrom - r.aFrom
        func sec(_ i: Int) -> Float {
            var s: Float = 0, n: Float = 0
            for j in i..<(i + 4) where j + k >= 0 && j + k < nb && j * nb + j + k < sim.count { s += sim[j * nb + j + k]; n += 1 }
            return n > 0 ? s / n : 0
        }
        var a = r.aFrom, b = r.aTo
        while a < b - 8, sec(a) < strict { a += 1 }
        while b > a + 8, sec(b - 3) < strict { b -= 1 }
        return Run(aFrom: a, aTo: b, bFrom: a + k, bTo: b + k, score: r.score)
    }

    /// For the log when nothing long was found: the closest 20 s.
    nonisolated static func bestWindow(_ sim: [Float], na: Int, nb: Int, rows: Int) -> (score: Float, row: Int)? {
        guard na >= rows, nb >= rows, sim.count == na * nb else { return nil }
        var best: (Float, Int)?
        for k in -(na - rows)...(nb - rows) {
            let i0 = max(0, -k)
            let i1 = min(na - 1, nb - 1 - k)
            guard i1 - i0 + 1 >= rows else { continue }
            var sum: Float = 0
            for i in i0..<(i0 + rows) { sum += sim[i * nb + i + k] }
            var i = i0
            while true {
                let v = sum / Float(rows)
                if best == nil || v > best!.0 { best = (v, i) }
                let next = i + rows
                guard next <= i1 else { break }
                sum += sim[next * nb + next + k] - sim[i * nb + i + k]
                i += 1
            }
        }
        return best.map { (score: $0.0, row: $0.1) }
    }

    /// Head or tail of one episode compared with the same part of its
    /// neighbours: the opening (or ending) and the studio's splash.
    nonisolated static func compare(_ target: Features, _ refs: [Features], part: Part, notes: inout [String]) -> [SkipSegment] {
        merge(pieces(target, refs, part: part, notes: &notes))
    }

    /// What `compare` finds, each shared stretch apart: not yet joined with
    /// the splash next to it.
    nonisolated static func pieces(_ target: Features, _ refs: [Features], part: Part, notes: inout [String]) -> [SkipSegment] {
        let step = frameStep
        let minShort = Int(2.5 / step)
        var long: [[SkipSegment]] = []
        var longScores: [[Float]] = []
        var short: [[SkipSegment]] = []
        for ref in refs {
            let sim = similarity(target, ref)
            let all = runs(sim, na: target.count, nb: ref.count, minRows: minShort)
            // Long: >= 55 s needs score >= 0.50; shorter (20–55 s) requires score >= 0.65
            // and is ignored in the late 4:20–9:20 window so shared BGM isn't mistaken for an OP.
            let maxLen = min(300.0, max(180.0, target.fileLength * 0.35))
            let longOnes = longRuns(sim, na: target.count, nb: ref.count, minRows: Int(20 / step)).map { trimEdges(sim, nb: ref.count, $0) }
                .filter { r in
                    let dur = Double(r.length) * step
                    guard dur <= maxLen else { return false }
                    if part == .headLate && dur < 55 { return false }
                    return dur >= 55 ? r.score >= 0.50 : r.score >= 0.65
                }
                .sorted { $0.length > $1.length }
            let mainKind: SkipSegment.Kind = part == .tail ? .ending : .opening
            if !longOnes.isEmpty {
                let picked = Array(longOnes.prefix(2)).map {
                    SkipSegment(kind: mainKind, from: target.time($0.aFrom), to: target.time($0.aTo))
                }
                long.append(picked)
                longScores.append(longOnes.prefix(2).map(\.score))
                notes.append(picked.enumerated().map { idx, seg in
                    String(format: "общий звук %@–%@ (%.2f)", Timecode.display(seg.from), Timecode.display(seg.to), longOnes[idx].score)
                }.joined(separator: ", "))
            } else {
                long.append([])
                longScores.append([])
                var note = "длинного общего звука нет"
                if let longest = all.max(by: { $0.length < $1.length }) {
                    note += ", самый длинный одинаковый кусок \(Int(Double(longest.length) * step)) с у \(Timecode.display(target.time(longest.aFrom)))"
                }
                if let w = bestWindow(sim, na: target.count, nb: ref.count, rows: Int(20 / step)) {
                    note += ", лучшие 20 с похожи на \(String(format: "%.2f", w.score)) у \(Timecode.display(target.time(w.row))) (нужно 0.45)"
                }
                notes.append(note)
            }
            // Short: the studio's splash at the very start or end of both files.
            let edge = all.filter { r in
                let seconds = Double(r.length) * step
                guard seconds >= shortestSplash, seconds < 20, r.score >= 0.8 else { return false }
                if part == .head {
                    return target.time(r.aFrom) <= 3.5 && ref.time(r.bFrom) <= 3.5
                } else if part == .tail {
                    return target.fileLength - target.time(r.aTo) <= 3.5 && ref.fileLength - ref.time(r.bTo) <= 3.5
                }
                return false
            }
            if let best = edge.max(by: { $0.length < $1.length }) {
                let kind: SkipSegment.Kind = part == .head ? .intro : .outro
                let from = part == .head ? 0 : target.time(best.aFrom)
                let to = part == .head ? target.time(best.aTo) : target.fileLength
                short.append([SkipSegment(kind: kind, from: from, to: to)])
            } else {
                short.append([])
            }
        }
        var out = agreeAll(long, scores: longScores, strongThreshold: part != .tail ? 55 : 55)
        if part != .tail { out = recapAfterOpening(out) }
        if let splash = agree(short) { out.append(splash) }
        if part == .tail, let preview = previewSting(target, refs) {
            notes.append("заставка перед анонсом у \(Timecode.display(preview.from))")
            out.append(preview)
        }
        return out
    }

    /// A second shared stretch right after a whole opening is the recap
    /// (One Piece: the neighbours retell the same scenes), not more of the
    /// song: kept apart, so the opening ends where the song does.
    nonisolated static func recapAfterOpening(_ list: [SkipSegment]) -> [SkipSegment] {
        let sorted = list.sorted { $0.from < $1.from }
        var out: [SkipSegment] = []
        for s in sorted {
            if let op = out.last, op.kind == .opening, op.to - op.from >= 55, s.kind == .opening,
               s.from - op.to <= 3, s.from >= op.to - 3 {
                let recap = SkipSegment(kind: .recap, from: max(s.from, op.to), to: s.to, hint: s.hint, source: s.source)
                if SkipSegment.plausible(recap) { out.append(recap); continue }
            }
            out.append(s)
        }
        return out
    }

    /// The opening to remember as the title's tune: one song, not two
    /// stretches joined (the song and what followed it).
    nonisolated static func tune(_ segs: [SkipSegment], pieces: [SkipSegment]) -> SkipSegment? {
        guard let op = segs.first(where: { $0.kind == .opening && $0.to - $0.from >= 55 }) else { return nil }
        let long = pieces.filter { p in
            p.kind != .intro && p.kind != .outro && p.to - p.from >= 20 && min(p.to, op.to) - max(p.from, op.from) > 5
        }
        return long.count == 1 ? op : nil
    }

    /// A short sting some tens of seconds before the end, the same in the
    /// neighbours and as far from their ends (One Piece's logo before the
    /// next episode's preview). The preview itself is new every time, so
    /// from the sting to the end is the ending. Two neighbours that hear
    /// it, or one that hears it almost exactly.
    nonisolated static func previewSting(_ target: Features, _ refs: [Features]) -> SkipSegment? {
        let step = frameStep
        var heard: [(from: Double, score: Float, ref: Int)] = []
        for (i, ref) in refs.enumerated() {
            for r in runs(target, ref, minRows: Int(2.5 / step), threshold: 0.7) {
                let toEnd = target.fileLength - target.time(r.aFrom)
                let refToEnd = ref.fileLength - ref.time(r.bFrom)
                if toEnd >= 15 && toEnd <= 100 && abs(toEnd - refToEnd) <= 6 {
                    heard.append((target.time(r.aFrom), r.score, i))
                }
            }
        }
        var starts = heard.filter { $0.score >= 0.9 }.map(\.from)
        for (i, a) in heard.enumerated() {
            for b in heard[(i + 1)...] where a.ref != b.ref && abs(a.from - b.from) <= 3 {
                starts.append(min(a.from, b.from))
            }
        }
        guard let from = starts.min() else { return nil }
        return SkipSegment(kind: .ending, from: from, to: target.fileLength)
    }

    /// Requires >= 2 neighbours to agree when we checked >= 2 neighbours and the match
    /// is short (< 55 s), so one-off shared BGM doesn't pass; full >= 55 s OP/ED
    /// can be confirmed by a single neighbour (e.g. ep 2 vs ep 3 when ep 1 has no ED).
    nonisolated static func agreeAll(_ perRef: [[SkipSegment]], scores: [[Float]]? = nil, strongThreshold: Double = 55) -> [SkipSegment] {
        var remaining = perRef
        var left = scores
        var out: [SkipSegment] = []
        while let seg = agree(remaining, scores: left, requirePairForShort: strongThreshold) {
            out.append(seg)
            let keep = remaining.map { row in row.map { min($0.to, seg.to) - max($0.from, seg.from) <= 5 } }
            remaining = zip(remaining, keep).map { row, k in zip(row, k).filter(\.1).map(\.0) }
            left = left.map { zip($0, keep).map { row, k in zip(row, k).filter(\.1).map(\.0) } }
            if out.count >= 2 { break }
        }
        return out
    }

    /// What the neighbours agree on: with three or more, at least two;
    /// boundaries averaged over those that found it.
    nonisolated static func agree(_ perRef: [[SkipSegment]], scores: [[Float]]? = nil, requirePairForShort: Double? = nil) -> SkipSegment? {
        let heard = perRef.indices.compactMap { i in
            perRef[i].first.map { (seg: $0, score: scores?[i].first ?? 0) }
        }
        let all = heard.map(\.seg)
        guard let first = all.first else { return nil }
        // Group with the longest one found.
        let anchor = all.max { ($0.to - $0.from) < ($1.to - $1.from) } ?? first
        let grouped = heard.filter { h in
            let s = h.seg
            let overlap = min(s.to, anchor.to) - max(s.from, anchor.from)
            return overlap >= 0.5 * min(s.to - s.from, anchor.to - anchor.from)
        }
        let group = grouped.map(\.seg)
        let need: Int
        if perRef.count >= 3 {
            need = 2
        } else if let minFull = requirePairForShort, perRef.count >= 2, (anchor.to - anchor.from) < minFull {
            need = 2
        } else {
            need = 1
        }
        guard group.count >= need else { return nil }
        let sure = grouped.map(\.score)
        // The retelling comes after the song: only its end is asked of the surest.
        return SkipSegment(kind: anchor.kind, from: edge(group.map(\.from), [], outer: { $0 < $1 }),
                           to: edge(group.map(\.to), sure, outer: { $0 > $1 }))
    }

    /// One edge the neighbours agree on: what most of them put within 3 s
    /// of each other, averaged. Neither average two edges far apart (a
    /// neighbour that shares only a piece of the song cut the opening
    /// mid-song) nor take the farther one (the next episode retells the
    /// start of this one right after the song): on a tie the neighbour that
    /// sounds most alike decides, the outer edge only when none is surer.
    nonisolated static func edge(_ values: [Double], _ sure: [Float], outer: (Double, Double) -> Bool) -> Double {
        let near = values.indices.map { i in values.indices.filter { abs(values[$0] - values[i]) <= 3 } }
        func surest(_ ids: [Int]) -> Float { ids.map { $0 < sure.count ? sure[$0] : 0 }.max() ?? 0 }
        let best = near.enumerated().max { a, b in
            if a.element.count != b.element.count { return a.element.count < b.element.count }
            let sa = surest(a.element), sb = surest(b.element)
            if abs(sa - sb) >= 0.02 { return sa < sb }
            return outer(values[b.offset], values[a.offset])
        }
        let picked = (best?.element ?? Array(values.indices)).map { values[$0] }
        return picked.reduce(0, +) / Double(max(1, picked.count))
    }

    /// A splash right next to the opening (or ending) becomes one skip.
    nonisolated static func merge(_ list: [SkipSegment]) -> [SkipSegment] {
        let sorted = list.sorted { $0.from < $1.from }
        var out: [SkipSegment] = []
        for s in sorted {
            // A recap stays apart from what is next to it: it has its own switch.
            if let last = out.last, s.from - last.to <= 3, (last.kind == .recap) == (s.kind == .recap) {
                let kind: SkipSegment.Kind
                if last.kind == .opening || s.kind == .opening { kind = .opening }
                else if last.kind == .ending || s.kind == .ending { kind = .ending }
                else { kind = last.kind }
                out[out.count - 1] = SkipSegment(kind: kind, from: last.from, to: max(last.to, s.to),
                                                 hint: last.isHint && s.isHint ? true : nil, source: last.source ?? s.source)
            } else {
                out.append(s)
            }
        }
        return out
    }

    // MARK: Patterns per title and dub

    struct Pattern {
        let kind: SkipSegment.Kind
        let features: Features
    }

    /// Finds each remembered piece in this episode's head or tail.
    nonisolated static func matchPatterns(_ patterns: [Pattern], in target: Features) -> [SkipSegment] {
        var out: [SkipSegment] = []
        for p in patterns {
            let short = p.kind == .intro || p.kind == .outro
            let need = max(Int((short ? shortestSplash : 2.5) / frameStep), Int(Double(p.features.count) * 0.8))
            let found = short
                ? runs(target, p.features, minRows: need, threshold: 0.8)
                : longRuns(similarity(target, p.features), na: target.count, nb: p.features.count,
                           minRows: max(Int(15 / frameStep), Int(Double(p.features.count) * 0.6)))
            guard let best = found.max(by: { $0.length < $1.length }) else { continue }
            var from = target.time(best.aFrom)
            var to = target.time(best.aTo)
            if p.kind == .intro && from <= 3.5 { from = 0 }
            if p.kind == .outro && target.fileLength - to <= 3.5 { to = target.fileLength }
            if p.kind == .intro && from > 3.5 { continue }
            if p.kind == .outro && target.fileLength - to > 3.5 { continue }
            out.append(SkipSegment(kind: p.kind, from: from, to: to))
        }
        return merge(out)
    }

    private func patternURL(_ titleKey: String, _ part: Part, _ index: Int) -> URL {
        let safe = titleKey.replacingOccurrences(of: "/", with: "_")
        return Self.patternFolder.appendingPathComponent("\(safe)-\(part.rawValue)-\(index).bin")
    }

    private func loadPatterns(_ titleKey: String, _ part: Part) -> [Pattern] {
        let kinds: [String: SkipSegment.Kind] = (Self.loadJSON("patterns-\(titleKey.replacingOccurrences(of: "/", with: "_"))-\(part.rawValue).json") as [String: String]?)?
            .compactMapValues { SkipSegment.Kind(rawValue: $0) } ?? [:]
        return kinds.keys.sorted().compactMap { k in
            guard let i = Int(k), let kind = kinds[k], let f = Features.load(patternURL(titleKey, part, i)) else { return nil }
            return Pattern(kind: kind, features: f)
        }
    }

    /// Keeps the pieces found in this episode, so the next ones only look for them.
    private func savePatterns(_ titleKey: String, _ part: Part, _ segs: [SkipSegment], from target: Features) {
        var kinds: [String: String] = [:]
        for (i, s) in segs.enumerated() {
            let step = Self.frameStep
            let a = Int(((s.from - target.start) / step).rounded(.down)) - 1
            let b = Int(((s.to - target.start) / step).rounded(.up))
            // The preview after the sting is new every time: nothing to remember.
            if s.kind == .ending, s.to >= target.fileLength - 0.5, s.to - s.from < 55 { continue }
            let piece = target.rows(a, b)
            guard piece.count >= Int(2.5 / step) else { continue }
            piece.save(patternURL(titleKey, part, i))
            kinds[String(i)] = s.kind.rawValue
        }
        Self.saveJSON(kinds, "patterns-\(titleKey.replacingOccurrences(of: "/", with: "_"))-\(part.rawValue).json")
    }

    // MARK: Openings of a title

    /// Every opening heard in this title, whatever the dub: a long series
    /// changes it every year or so.
    private func loadMelodies(_ slug: String) -> [Pattern] {
        let ids: [Int] = Self.loadJSON(Self.melodyList(slug)) ?? []
        return ids.compactMap { i in Features.load(melodyURL(slug, i)).map { Pattern(kind: .opening, features: $0) } }
    }

    private func learnMelody(_ slug: String, _ s: SkipSegment, from target: Features) {
        let step = Self.frameStep
        let a = Int(((s.from - target.start) / step).rounded(.down))
        let b = Int(((s.to - target.start) / step).rounded(.up))
        let tune = target.rows(a, b)
        guard tune.count >= Int(55 / step) else { return }
        var known = loadMelodies(slug)
        // Already known: the same tune starts this episode.
        if let hit = Self.matchMelody(known, in: target.rows(0, Int(Self.quickLength / step) + a)),
           abs(hit.from - s.from) < 3 { return }
        var ids: [Int] = Self.loadJSON(Self.melodyList(slug)) ?? []
        let id = (ids.max() ?? -1) + 1
        tune.save(melodyURL(slug, id))
        ids.append(id)
        // The newest dozen.
        while ids.count > 12 {
            try? FileManager.default.removeItem(at: melodyURL(slug, ids.removeFirst()))
            known.removeFirst()
        }
        Self.saveJSON(ids, Self.melodyList(slug))
        log("Пропуски: запомнил опенинг тайтла (\(Timecode.display(s.to - s.from))), всего \(ids.count)")
    }

    private static func melodyList(_ slug: String) -> String {
        "melodies-\(slug.replacingOccurrences(of: "/", with: "_")).json"
    }

    private func melodyURL(_ slug: String, _ i: Int) -> URL {
        Self.patternFolder.appendingPathComponent("melody-\(slug.replacingOccurrences(of: "/", with: "_"))-\(i).bin")
    }

    /// A known opening in the first minutes. `endHeard` false: the sound
    /// read ends before the tune does (the first 1.5 min), so the end is
    /// only the tune's length for now and is listened for in the head.
    struct MelodyHit {
        let segment: SkipSegment
        let endHeard: Bool
    }

    /// Where a known opening starts and ends: both where this episode's
    /// sound matches the tune. A tune remembered with a few seconds of what
    /// followed it no longer stretches every episode's opening.
    nonisolated static func findMelody(_ melodies: [Pattern], in target: Features) -> MelodyHit? {
        var best: (hit: MelodyHit, rows: Int)?
        for m in melodies {
            let sim = similarity(target, m.features)
            let found = longRuns(sim, na: target.count, nb: m.features.count, minRows: Int(15 / frameStep))
            guard let raw = found.max(by: { $0.length < $1.length }) else { continue }
            let run = trimEdges(sim, nb: m.features.count, raw)
            let start = target.time(run.aFrom) - Double(run.bFrom) * frameStep - frameStep
            guard start > -3 else { continue }
            // The match stops before the sound read does: its end is heard.
            let heard = run.aTo < target.count - 1 - Int(4 / frameStep)
            var end = heard ? target.time(run.aTo) : max(0, start) + Double(m.features.count) * frameStep
            if target.fileLength > 0 { end = min(end, target.fileLength) }
            guard end - max(0, start) >= 15 else { continue }
            let hit = MelodyHit(segment: SkipSegment(kind: .opening, from: max(0, start), to: end), endHeard: heard)
            if best == nil || run.length > best!.rows { best = (hit, run.length) }
        }
        return best?.hit
    }

    nonisolated static func matchMelody(_ melodies: [Pattern], in target: Features) -> SkipSegment? {
        findMelody(melodies, in: target)?.segment
    }

    // MARK: Files

    /// Sound features: can be thrown away by the system.
    nonisolated static var cacheFolder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SkipFeatures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Results and remembered pieces: kept.
    nonisolated static var patternFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Skips2 since 1.7: what 1.6 found was often only a piece of the
        // opening, so it is looked for again.
        var dir = base.appendingPathComponent("Skips4", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    /// After the search changed: what an older one found, learned and read
    /// is dropped, once. The bases' MAL ids stay.
    nonisolated static func forgetOlderSearch(in folder: URL = patternFolder, cache: URL = cacheFolder) {
        let stamp = folder.appendingPathComponent("algorithm.json")
        let was = (try? Data(contentsOf: stamp)).flatMap { try? JSONDecoder().decode(Int.self, from: $0) }
        guard was != algorithm else { return }
        let fm = FileManager.default
        let keep: Set<String> = ["skips.json", "malids.json"]
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(name) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
        for name in (try? fm.contentsOfDirectory(atPath: cache.path)) ?? [] {
            try? fm.removeItem(at: cache.appendingPathComponent(name))
        }
        try? JSONEncoder().encode(algorithm).write(to: stamp, options: .atomic)
        if was != nil || fm.fileExists(atPath: folder.appendingPathComponent("skips.json").path) {
            log("Пропуски: поиск по звуку обновлён — серии проверятся заново")
        }
    }

    nonisolated static func loadJSON<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: patternFolder.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    nonisolated static func saveJSON<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: patternFolder.appendingPathComponent(name), options: .atomic)
    }
}
