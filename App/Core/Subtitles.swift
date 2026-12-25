import Foundation

struct SubtitleCue {
    let start: Double
    let end: Double
    let text: String
}

/// Minimal WebVTT and ASS reader: timing and plain text, styling is dropped.
enum SubtitleParser {
    static func parse(_ text: String, format: String) -> [SubtitleCue] {
        let cues = format.contains("ass") || text.contains("[Events]") ? parseASS(text) : parseVTT(text)
        return cues.sorted { $0.start < $1.start }
    }

    static func parseVTT(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[i].components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = time(parts[0]),
                  let end = time(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "")
            else { continue }
            let body = lines[(i + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { cues.append(SubtitleCue(start: start, end: end, text: decodeEntities(body))) }
        }
        return cues
    }

    static func parseASS(_ text: String) -> [SubtitleCue] {
        var format = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
        var cues: [SubtitleCue] = []
        var inEvents = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inEvents = line.lowercased() == "[events]"; continue }
            guard inEvents else { continue }
            if line.lowercased().hasPrefix("format:") {
                format = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                continue
            }
            guard line.hasPrefix("Dialogue:") else { continue }
            let fields = line.dropFirst(9).split(separator: ",", maxSplits: max(0, format.count - 1), omittingEmptySubsequences: false)
                .map { String($0) }
            guard fields.count == format.count,
                  let si = format.firstIndex(of: "start"), let ei = format.firstIndex(of: "end"),
                  let ti = format.firstIndex(of: "text"),
                  let start = time(fields[si]), let end = time(fields[ei]) else { continue }
            // A copy drawn only as an outline under the real line: its fill is see-through.
            if hiddenFill(fields[ti]) { continue }
            let body = fields[ti]
                .replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { cues.append(SubtitleCue(start: start, end: end, text: body)) }
        }
        return cues
    }

    /// "01:02:03.456", "02:03.456", "1:02:03.45" or "01:02:03,456".
    static func time(_ s: String) -> Double? {
        let parts = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for p in parts {
            guard let v = Double(p) else { return nil }
            total = total * 60 + v
        }
        return total
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    /// The line's own tags make its fill fully see-through (\1a&HFF& or \alpha&HFF&).
    static func hiddenFill(_ text: String) -> Bool {
        guard let tags = text.range(of: "^\\{[^}]*\\}", options: .regularExpression) else { return false }
        return text[tags].range(of: "\\\\(1a|alpha)&?H?FF", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Text shown at `t`, nil when nothing is on screen. A line repeated at
    /// the same moment (a sign and its outline copy) shows once.
    static func text(at t: Double, in cues: [SubtitleCue]) -> String? {
        var seen = Set<String>()
        let active = cues.filter { $0.start <= t && t < $0.end && seen.insert($0.text).inserted }
        return active.isEmpty ? nil : active.map(\.text).joined(separator: "\n")
    }
}
