import Foundation

struct Report {
    let rows: [Row]
    let opts: Opts

    static func t(_ x: Double) -> String { Timecode.display(x) }
    static func span(_ s: Seg?) -> String { s.map { "\(t($0.from))–\(t($0.to))" } ?? "—" }
    static func spans(_ list: [Seg], _ kinds: [String]) -> String {
        let l = list.filter { kinds.contains($0.kind) }
        return l.isEmpty ? "—" : l.map { ($0.kind == "intro" || $0.kind == "outro" ? "заст. " : "") + span($0) }.joined(separator: ", ")
    }

    /// The reference for a kind: this dub's own Kodik marks, else AniSkip, else Anime-Skip.
    static func ref(_ r: Row, _ kind: String) -> (Seg, String)? {
        if let s = r.truth?.first(where: { $0.kind == kind }) { return (s, "Э") }
        if r.truth != nil { return nil }
        if let s = r.kodik.first(where: { $0.kind == kind }) { return (s, "K") }
        if let s = r.aniskip.first(where: { $0.kind == kind }) { return (s, "A") }
        if let s = r.animeskip.first(where: { $0.kind == kind }) { return (s, "S") }
        return nil
    }

    static func err(_ s: Seg?, _ ref: (Seg, String)?) -> (text: String, worst: Double?) {
        guard let ref else { return ("нет метки", nil) }
        guard let s else { return ("не найден (\(ref.1))", nil) }
        let a = s.from - ref.0.from, b = s.to - ref.0.to
        return (String(format: "%+.1f / %+.1f (%@)", a, b, ref.1), max(abs(a), abs(b)))
    }

    struct Acc {
        var found = 0, total = 0
        var errs: [Double] = []
        mutating func add(_ s: Seg?, _ e: Double?) { total += 1; if s != nil { found += 1 }; if let e { errs.append(e) } }
        var text: String {
            guard total > 0 else { return "—" }
            var out = "\(found)/\(total)"
            if !errs.isEmpty {
                let sorted = errs.sorted()
                let med = sorted[sorted.count / 2]
                let ok = errs.filter { $0 <= 3 }.count
                out += String(format: "; медиана %.1f с, ≤3 с: %d/%d", med, ok, errs.count)
            }
            return out
        }
    }

    func write(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let first = rows.first?.number ?? "?", last = rows.last?.number ?? "?"
        var md = "# Стенд поиска пропусков: One Piece, \(opts.team), серии \(first)–\(last)\n\n"
        let df = DateFormatter(); df.dateFormat = "dd.MM.yyyy HH:mm"; df.timeZone = TimeZone(identifier: "Europe/Moscow")
        md += "Прогон: \(df.string(from: Date())) МСК. Режим способа 1: \(opts.cold ? "каждая серия с нуля (без памяти о прошлых)" : "по порядку, как при просмотре (помнит прошлые серии)").\n\n"
        md += "Ошибка границ: (найдено − метка) для начала / конца, в секундах. Метка: Э — эталон (строгая сверка с 4 соседними сериями по всему звуку), K — Kodik этой озвучки, A — AniSkip, S — Anime-Skip.\n"
        md += "Способы 2 и 3 строятся на опенинге/эндинге способа 1; их время и МБ — свои (чтение начала, конца и, для способа 2, целых соседних серий).\n\n"
        md += "## По сериям\n\n"
        md += "| Серия | Способ | Время, с | МБ | Опенинг | Пересказ | Эндинг | Анонс | Ош. ОП | Ош. пересказа | Ош. ЭД |\n"
        md += "|---|---|---:|---:|---|---|---|---|---|---|---|\n"
        var a1op = Acc(), a1ed = Acc(), a1rc = Acc()
        var a2rc = Acc(), a2pv = Acc(), a2pa = Acc()
        var a3op = Acc(), a3ed = Acc(), a3rop = Acc(), a3red = Acc()
        var h: [String: Acc] = [:]
        func human(_ key: String, _ seg: Seg?, _ r: Row, _ kind: String) {
            guard let raw = r.aniskipRaw?.first(where: { $0.kind == kind }) else { return }
            var a = h[key] ?? Acc()
            a.add(seg, seg.map { max(abs($0.from - raw.from), abs($0.to - raw.to)) })
            h[key] = a
        }
        var t1: [Double] = [], m1: [Double] = [], t2: [Double] = [], m2: [Double] = [], t3: [Double] = [], m3: [Double] = []
        var csv = "episode,method,seconds,mb,opening,recap,ending,preview\n"
        for r in rows {
            if let p = r.problem { md += "| \(r.number) | — | | | \(p) | | | | | | |\n"; continue }
            let rOp = Self.ref(r, "opening"), rEd = Self.ref(r, "ending"), rRc = Self.ref(r, "recap")
            let op1 = r.m1.first { $0.kind == "opening" }, ed1 = r.m1.first { $0.kind == "ending" }, rc1 = r.m1.first { $0.kind == "recap" }
            let e1op = Self.err(op1, rOp), e1ed = Self.err(ed1, rEd)
            // An opening that starts with the dub's splash is compared from the splash's end.
            let op1h = op1.map { o -> Seg in
                if let intro = r.m1.first(where: { $0.kind == "intro" && $0.to <= o.from + 1 }) { return Seg(kind: "opening", from: intro.to, to: o.to) }
                return o
            }
            human("1op", op1h, r, "opening"); human("1ed", ed1, r, "ending")
            human("3aop", r.saOp, r, "opening"); human("3aed", r.saEd, r, "ending")
            human("3bop", r.refinedOp, r, "opening"); human("3bed", r.refinedEd, r, "ending")
            a1op.add(op1, e1op.worst); a1ed.add(ed1, e1ed.worst); a1rc.add(rc1, nil)
            t1.append(r.m1Time); m1.append(r.m1MB)
            md += "| \(r.number) | 1. соседние серии | \(String(format: "%.1f", r.m1Time)) | \(String(format: "%.1f", r.m1MB)) | \(Self.spans(r.m1, ["intro", "opening"])) | \(Self.spans(r.m1, ["recap"])) | \(Self.spans(r.m1, ["ending", "outro"])) | — | \(e1op.text) | — | \(e1ed.text) |\n"
            let e2rc = Self.err(r.recap, rRc)
            a2rc.add(r.recap, e2rc.worst); a2pv.add(r.preview, nil)
            t2.append(r.m2Time); m2.append(r.m2MB)
            if let pa = r.previewAfterEnding { a2pa.add(pa, nil) } else { a2pa.add(nil, nil) }
            md += "| \(r.number) | 2б. анонс = после эндинга | | | | | | \(Self.span(r.previewAfterEnding)) | | | |\n"
            md += "| \(r.number) | 2. пред./след. серия | \(String(format: "%.1f", r.m2Time)) | \(String(format: "%.1f", r.m2MB)) | (из 1) | \(Self.span(r.recap)) | (из 1) | \(Self.span(r.preview)) | | \(e2rc.text) | |\n"
            let e3op = Self.err(r.saOp, rOp), e3ed = Self.err(r.saEd, rEd)
            a3op.add(r.saOp, e3op.worst); a3ed.add(r.saEd, e3ed.worst)
            t3.append(r.m3Time); m3.append(r.m3MB)
            md += "| \(r.number) | 3а. SoundAnalysis сам | \(String(format: "%.1f", r.m3Time)) | \(String(format: "%.1f", r.m3MB)) | \(Self.span(r.saOp)) | — | \(Self.span(r.saEd)) | — | \(e3op.text) | — | \(e3ed.text) |\n"
            let e4op = Self.err(r.refinedOp, rOp), e4ed = Self.err(r.refinedEd, rEd)
            a3rop.add(r.refinedOp, e4op.worst); a3red.add(r.refinedEd, e4ed.worst)
            md += "| \(r.number) | 3б. способ 1 + SoundAnalysis | | | \(Self.span(r.refinedOp)) | — | \(Self.span(r.refinedEd)) | — | \(e4op.text) | — | \(e4ed.text) |\n"
            var marks = [("Kodik (\(opts.team))", r.kodik), ("AniSkip (сдвиг приложения)", r.aniskip), ("Anime-Skip", r.animeskip)]
            if let raw = r.aniskipRaw { marks.insert(("AniSkip без сдвига", raw), at: 2) }
            if let t = r.truth { marks.insert(("ЭТАЛОН", t), at: 0) }
            for (name, list) in marks {
                md += "| \(r.number) | метки: \(name) | | | \(Self.spans(list, ["intro", "opening"])) | \(Self.spans(list, ["recap"])) | \(Self.spans(list, ["ending", "outro"])) | | | | |\n"
            }
            func c(_ s: Seg?) -> String { s.map { String(format: "%.2f-%.2f", $0.from, $0.to) } ?? "" }
            csv += "\(r.number),1,\(r.m1Time),\(r.m1MB),\(c(op1)),\(c(rc1)),\(c(ed1)),\n"
            csv += "\(r.number),2,\(r.m2Time),\(r.m2MB),,\(c(r.recap)),,\(c(r.preview))\n"
            csv += "\(r.number),3a,\(r.m3Time),\(r.m3MB),\(c(r.saOp)),,\(c(r.saEd)),\n"
            csv += "\(r.number),3b,,,\(c(r.refinedOp)),,\(c(r.refinedEd)),\n"
        }
        func avg(_ x: [Double]) -> String { x.isEmpty ? "—" : String(format: "%.1f", x.reduce(0, +) / Double(x.count)) }
        func sum(_ x: [Double]) -> String { String(format: "%.0f", x.reduce(0, +)) }
        md += "\n## Итог по способам\n\n"
        md += "Найдено: в скольких сериях; ошибка — наибольшая из двух границ относительно метки.\n\n"
        md += "| Способ | Время, с (среднее) | МБ (среднее / всего) | Опенинг | Пересказ | Эндинг | Анонс |\n|---|---:|---|---|---|---|---|\n"
        md += "| 1. соседние серии | \(avg(t1)) | \(avg(m1)) / \(sum(m1)) | \(a1op.text) | \(a1rc.text) | \(a1ed.text) | — |\n"
        md += "| 2. пред./след. серия | \(avg(t2)) | \(avg(m2)) / \(sum(m2)) | (из 1) | \(a2rc.text) | (из 1) | \(a2pv.text) |\n"
        md += "| 2б. анонс = после эндинга | 0 | 0 | — | — | — | \(a2pa.text) |\n"
        md += "| 3а. SoundAnalysis сам | \(avg(t3)) | \(avg(m3)) / \(sum(m3)) | \(a3op.text) | — | \(a3ed.text) | — |\n"
        md += "| 3б. способ 1 + SoundAnalysis | +\(avg(t3.map { _ in 0 })) | 0 сверх 1 | \(a3rop.text) | — | \(a3red.text) | — |\n"
        md += "\n### Проверка по AniSkip без сдвига (метки людей, японский релиз; только серии, где они есть)\n\n"
        md += "| Способ | Опенинг | Эндинг |\n|---|---|---|\n"
        md += "| 1. соседние серии | \(h["1op"]?.text ?? "—") | \(h["1ed"]?.text ?? "—") |\n"
        md += "| 3а. SoundAnalysis сам | \(h["3aop"]?.text ?? "—") | \(h["3aed"]?.text ?? "—") |\n"
        md += "| 3б. способ 1 + SoundAnalysis | \(h["3bop"]?.text ?? "—") | \(h["3bed"]?.text ?? "—") |\n"
        md += "\n## Заметки способа 2 (что совпало с соседними сериями)\n\n"
        for r in rows where r.problem == nil { md += "- \(r.number): \(r.m2Note)\n" }
        md += "\n## Что сказал способ 1 (журнал)\n\n"
        for r in rows where !r.m1Note.isEmpty { md += "- \(r.number): \(r.m1Note)\n" }
        try md.write(to: dir.appendingPathComponent("skipbench.md"), atomically: true, encoding: .utf8)
        try csv.write(to: dir.appendingPathComponent("skipbench.csv"), atomically: true, encoding: .utf8)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(rows).write(to: dir.appendingPathComponent("skipbench.json"))
        print("Таблица: \(dir.appendingPathComponent("skipbench.md").path)")
    }
}
