import Foundation
import Observation

/// In-app log, shown in Settings → Logs so problems can be sent as a screenshot.
/// Lines are also written to a file straight away, so after a crash the
/// previous run's log is still there. Never log tokens, codes or passwords.
@Observable
final class Log {
    static let shared = Log()

    private(set) var lines: [String] = []
    /// Log of the previous launch (useful after a crash).
    let previous: [String]

    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var handle: FileHandle?
    @ObservationIgnored private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private init() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let current = dir.appendingPathComponent("log.txt")
        let old = dir.appendingPathComponent("log-previous.txt")
        let fm = FileManager.default
        if fm.fileExists(atPath: current.path) {
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: current, to: old)
        }
        previous = ((try? String(contentsOf: old, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
        fm.createFile(atPath: current.path, contents: nil)
        handle = try? FileHandle(forWritingTo: current)
    }

    func add(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)"
        print(line)
        lock.lock()
        if let data = (line + "\n").data(using: .utf8) {
            try? handle?.write(contentsOf: data)
        }
        lock.unlock()
        DispatchQueue.main.async {
            self.lines.append(line)
            if self.lines.count > 600 { self.lines.removeFirst(self.lines.count - 600) }
        }
    }

    func clear() {
        DispatchQueue.main.async { self.lines.removeAll() }
    }

    var text: String { lines.joined(separator: "\n") }
    var previousText: String { previous.joined(separator: "\n") }
}

func log(_ message: String) {
    Log.shared.add(message)
}
