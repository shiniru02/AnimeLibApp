import SwiftUI

/// The site is silent: it is asked quietly now and then, by one small
/// request for all the screens that wait, and they renew once it answers.
@MainActor
@Observable
final class SiteWatch {
    static let shared = SiteWatch(every: pause) { await API.shared.answers() }

    private static let pause: Double = {
        #if DEBUG
        if API.silentFor > 0 { return 4 }
        #endif
        return 18
    }()

    /// Goes up each time the site answers while somebody waits.
    private(set) var answers = 0

    @ObservationIgnored private let every: Double
    @ObservationIgnored private let ask: @Sendable () async -> Bool
    @ObservationIgnored private var waiting = Set<UUID>()
    @ObservationIgnored private var turn: Task<Void, Never>?

    init(every: Double, ask: @escaping @Sendable () async -> Bool) {
        self.every = every
        self.ask = ask
    }

    /// No answer at all, not a refusal: asking again later makes sense.
    nonisolated static func isSilence(_ error: Error) -> Bool {
        if let e = error as? URLError { return e.code != .cancelled }
        if let e = error as? APIError { return e.status >= 500 }
        return false
    }

    func wait(_ id: UUID) {
        guard waiting.insert(id).inserted, turn == nil else { return }
        log("Сайт молчит, тихо проверяю раз в \(Int(every)) с")
        start(after: every)
    }

    func done(_ id: UUID) {
        waiting.remove(id)
        guard waiting.isEmpty else { return }
        turn?.cancel()
        turn = nil
    }

    /// The internet is back: no need to wait for the next turn.
    func askNow() {
        guard !waiting.isEmpty else { return }
        turn?.cancel()
        start(after: 0)
    }

    private func start(after first: Double) {
        turn = Task { [weak self, every] in
            var pause = first
            while true {
                try? await Task.sleep(for: .seconds(pause))
                pause = every
                guard !Task.isCancelled, let self else { return }
                // Nobody looks, or there is nothing to ask over.
                guard UIApplication.shared.applicationState != .background, SiteSync.shared.online else { continue }
                let answered = await self.ask()
                guard !Task.isCancelled else { return }
                if answered {
                    log("Сайт снова отвечает, обновляю экраны")
                    self.answers += 1
                }
            }
        }
    }
}

private struct RenewsWithSite: ViewModifier {
    let silent: Bool
    let renew: () async -> Void
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: silent, initial: true) { _, on in
                if on { SiteWatch.shared.wait(id) } else { SiteWatch.shared.done(id) }
            }
            .onAppear { if silent { SiteWatch.shared.wait(id) } }
            .onDisappear { SiteWatch.shared.done(id) }
            .onChange(of: SiteWatch.shared.answers) { _, _ in
                if silent { Task { await renew() } }
            }
    }
}

extension View {
    /// While the site is `silent` for this screen, it is renewed as soon as
    /// the site answers again; nothing is shown about it.
    func renewsWhenSiteAnswers(_ silent: Bool, _ renew: @escaping () async -> Void) -> some View {
        modifier(RenewsWithSite(silent: silent, renew: renew))
    }
}
