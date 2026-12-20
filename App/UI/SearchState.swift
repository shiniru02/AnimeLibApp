import Observation
import SwiftUI
import UIKit

/// The title search that slides out of the tab bar's round button: the bar
/// holds the field, the catalog page shows what it finds.
@MainActor
@Observable
final class SearchState {
    static let shared = SearchState()

    /// The field is out and the tabs have slid away.
    private(set) var active = false
    var text = ""
    /// Searches sent with the keyboard's «Найти», newest first.
    private(set) var recent: [String]
    /// Goes up on every open: the field calls up the keyboard each time,
    /// as the system search tab does in Aidoku.
    private(set) var focusRequest = 0

    nonisolated static let key = "recentSearches"

    private init() {
        recent = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
    }

    func open() {
        focusRequest += 1
        guard !active else { return }
        active = true
    }

    func close() {
        // The keyboard goes first, in this same moment, so it slides down
        // together with the field instead of after it.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        remember(text)
        text = ""
        active = false
    }

    func remember(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return }
        recent.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        recent.insert(q, at: 0)
        if recent.count > 20 { recent.removeLast(recent.count - 20) }
        UserDefaults.standard.set(recent, forKey: Self.key)
    }

    /// The searches made on another device.
    func take(_ list: [String]) {
        recent = list
        UserDefaults.standard.set(recent, forKey: Self.key)
    }

    func forget(_ q: String) {
        recent.removeAll { $0 == q }
        UserDefaults.standard.set(recent, forKey: Self.key)
    }
}
