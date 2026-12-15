import ActivityKit
import Foundation

/// The download Live Activity, shared by the app and its widget extension.
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// The title being downloaded, «Ван-Пис».
        var anime: String
        /// The line under it: «Серия 759 · 1 из 3», or how it ended.
        var line: String
        var fraction: Double
        var done: Int
        var total: Int
        /// While the app sleeps iOS doesn't tell it how the download goes, so
        /// the ring fills and the time left counts down by themselves between
        /// these two moments (an estimate from the speed so far).
        var etaStart: Date?
        var etaEnd: Date?
        var finished: Bool
        var failed: Int
        /// The title's cover as a small picture (under 1.7 KB): the widget
        /// can't load pictures itself and the whole state has to stay under
        /// 4 KB. Used when the shared file below can't be read.
        var cover: Data?
        /// The full cover's file name in the app group's shared folder.
        var coverFile: String?
    }
}
