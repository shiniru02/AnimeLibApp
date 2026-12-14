import SwiftUI

struct SearchView: View {
    @Namespace private var ns
    @State private var text = ""
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if query.isEmpty {
                    ContentUnavailableView("Поиск по AnimeLib", systemImage: "magnifyingglass",
                                           description: Text("Введите название на русском, английском или японском."))
                } else {
                    AnimeGrid(namespace: ns, load: { [query] page in
                        try await API.shared.catalog(page: page, query: query, sort: nil)
                    }, reloadKey: query)
                    .id(query)
                }
            }
            .navigationTitle("Поиск")
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Название")
            .onSubmit(of: .search) { query = text.trimmingCharacters(in: .whitespaces) }
            .task(id: text) {
                // Search while typing, after a short pause.
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
                let q = text.trimmingCharacters(in: .whitespaces)
                if q.count >= 2 || q.isEmpty { query = q }
            }
            .animeDestinations(ns)
        }
    }
}
