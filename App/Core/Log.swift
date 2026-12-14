import Foundation
import Observation

/// In-app log, shown in Settings → Logs so problems can be sent as a screenshot.
/// Never log tokens, codes or passwords.
@Observable
final class Log {
    static let shared = Log()
    private(set) var lines: [String] = []
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    func add(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)"
        print(line)
        DispatchQueue.main.async {
            self.lines.append(line)
            if self.lines.count > 600 { self.lines.removeFirst(self.lines.count - 600) }
        }
    }

    func clear() {
        DispatchQueue.main.async { self.lines.removeAll() }
    }

    var text: String { lines.joined(separator: "\n") }
}

func log(_ message: String) {
    Log.shared.add(message)
}
