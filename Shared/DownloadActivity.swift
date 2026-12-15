import ActivityKit
import Foundation

/// The download Live Activity, shared by the app and its widget extension.
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// «Скачивание · 2 из 5» or «Скачано».
        var title: String
        /// The title and episode being downloaded.
        var detail: String
        var fraction: Double
        var done: Int
        var total: Int
        /// While the app sleeps iOS doesn't tell it how the download goes, so
        /// the bar fills by itself between these two moments (an estimate
        /// from the speed so far).
        var etaStart: Date?
        var etaEnd: Date?
        var finished: Bool
        var failed: Int
    }
}
