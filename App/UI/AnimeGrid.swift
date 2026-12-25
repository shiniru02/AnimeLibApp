import SwiftUI

typealias PageLoader = (Int) async throws -> (items: [Anime], hasNext: Bool)

/// Paged grid of covers.
struct AnimeGrid: View {
    let namespace: Namespace.ID
    let load: PageLoader
    var reloadKey: String = ""
    /// How many titles the list has, if known: a new number brings the titles
    /// again, in place.
    var count: Int?

    @State private var items: [Anime] = []
    @State private var page = 1
    @State private var hasNext = true
    @State private var loading = false
    @State private var error: String?
    @State private var loadedKey: String?
    /// Bumped when a load was cut off, so the spinner tries again.
    @State private var attempt = 0
    @State private var retries = 0
    /// Shown from the phone until the site answers.
    @State private var old = false

    @AppStorage(Prefs.Key.gridColumnsPortrait) private var portraitColumns = 0
    @AppStorage(Prefs.Key.gridColumnsLandscape) private var landscapeColumns = 0
    @State private var size: CGSize = .zero

    /// As many as the settings say for this way up, or as many as fit.
    private var columns: [GridItem] {
        let n = size.width > size.height ? landscapeColumns : portraitColumns
        guard n > 0 else { return [GridItem(.adaptive(minimum: 108, maximum: 160), spacing: 12)] }
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: n)
    }

    var body: some View {
        ScrollView {
            grid
        }
        .tabBarRoom()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .refreshable { await reload() }
        .task(id: reloadKey) {
            // Coming back from a title must not reset the scroll position.
            guard loadedKey != reloadKey || (items.isEmpty && error == nil) || old else { return }
            loadedKey = reloadKey
            // Its own task: iOS cancels the view's task when the screen
            // blinks out for a moment (a tab switch, the player closing), and
            // the list stayed blank.
            await Task { await reload() }.value
        }
        .onChange(of: count) { _, _ in Task { await renew() } }
        .animation(.default, value: items.count)
    }

    @ViewBuilder
    private var grid: some View {
        Group {
            if items.isEmpty, let error {
                ErrorView(message: error) { Task { await reload() } }
                    .padding(.top, 80)
            } else if items.isEmpty, !loading, !hasNext {
                ContentUnavailableView("Ничего не нашлось", systemImage: "magnifyingglass")
                    .padding(.top, 80)
            } else if items.isEmpty {
                // Nothing yet: a spinner, never a blank page. A load that was
                // cut off starts again here.
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                    .task(id: attempt) {
                        if !loading { await Task { await loadMore() }.value }
                    }
            } else {
                if old, error != nil { NotRenewed() }
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(items) { anime in
                        AnimeLink(anime: anime, namespace: namespace)
                            .onAppear {
                                if anime == items.last { Task { await loadMore() } }
                            }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                if loading, !old {
                    ProgressView().padding(24)
                }
                // The last row clears the floating tab bar.
                Color.clear.frame(height: 90)
            }
        }
    }

    /// A load cut off with nothing on screen: try again shortly, outside the
    /// view's own task.
    private func retrySoon() {
        guard items.isEmpty || old, retries < 5 else { return }
        retries += 1
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            if items.isEmpty || old, !loading { await loadMore() }
        }
    }

    private func reload() async {
        retries = 0
        page = 1
        hasNext = true
        error = nil
        if !old { items = [] }
        await loadMore()
    }

    /// The pages shown, read again under the titles on screen: no spinner,
    /// and the page stays where it was scrolled to.
    private func renew() async {
        guard !loading else { return }
        guard !items.isEmpty, !old else { return await reload() }
        loading = true
        defer { loading = false }
        var fresh: [Anime] = []
        var more = false
        for p in 1..<max(page, 2) {
            guard let r = try? await load(p) else { return }
            let known = Set(fresh.map(\.slug))
            fresh += r.items.filter { !known.contains($0.slug) }
            more = r.hasNext && !r.items.isEmpty
            if !more { break }
        }
        items = fresh
        hasNext = more
    }

    private func loadMore() async {
        guard !loading, hasNext else { return }
        loading = true
        defer { loading = false }
        if page == 1, items.isEmpty, let last = await API.kept({ try await load(1) }), !last.items.isEmpty {
            items = last.items
            old = true
        }
        do {
            let r = try await load(page)
            if old {
                old = false
                items = []
            }
            let known = Set(items.map(\.slug))
            items += r.items.filter { !known.contains($0.slug) }
            hasNext = r.hasNext && !r.items.isEmpty
            page += 1
        } catch is CancellationError {
            log("Список: загрузка страницы \(page) прервана")
            retrySoon()
        } catch {
            if (error as? URLError)?.code == .cancelled {
                log("Список: запрос страницы \(page) отменён")
                retrySoon()
                return
            }
            log("Список: страница \(page) не загрузилась — \(error.localizedDescription)")
            self.error = error.localizedDescription
            hasNext = false
        }
    }
}

struct AnimeGridScreen: View {
    let title: String
    let namespace: Namespace.ID
    let load: PageLoader

    var body: some View {
        AnimeGrid(namespace: namespace, load: load)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .logsScreen("Подборка «\(title)»")
    }
}

/// The site didn't answer: what is shown is from last time.
struct NotRenewed: View {
    var body: some View {
        Label("Сайт не ответил. Показано с прошлого раза.", systemImage: "wifi.exclamationmark")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .accessibilityIdentifier("notRenewed")
    }
}
