import SwiftUI

/// Catalog with search: a row per listing, each opens the full grid; typing
/// in the search field shows the results instead.
struct BrowseView: View {
    /// Goes up each time the tab bar's round button is pressed with the
    /// catalog already open: the search field gets the keyboard.
    var focusRequest = 0
    @FocusState private var searchFocused: Bool
    @Namespace private var ns
    @State private var rows: [API.Sort: [Anime]] = [:]
    @State private var errors: [API.Sort: String] = [:]
    @State private var text = ""
    @State private var query = ""

    private static let sorts: [API.Sort] = [.views, .last_episode_at, .rate_avg, .created_at]

    var body: some View {
        NavigationStack {
            Group {
                if query.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            ForEach(Self.sorts) { sort in
                                row(sort)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .refreshable { await loadAll() }
                } else {
                    AnimeGrid(namespace: ns, load: { [query] page in
                        try await API.shared.catalog(page: page, query: query, sort: nil)
                    }, reloadKey: query)
                    .id(query)
                }
            }
            .navigationTitle("Каталог")
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Поиск по названию")
            .searchFocused($searchFocused)
            .onChange(of: focusRequest) { _, _ in searchFocused = true }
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
        .task { if rows.count < Self.sorts.count { await loadAll() } }
    }

    private func row(_ sort: API.Sort) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: CatalogRoute(sort: sort)) {
                HStack(spacing: 4) {
                    Text(sort.title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    if let items = rows[sort] {
                        ForEach(items) { anime in
                            AnimeLink(anime: anime, namespace: ns)
                                .frame(width: 118)
                        }
                    } else if let error = errors[sort] {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Button("Повторить") { Task { await load(sort) } }
                                .font(.footnote.weight(.semibold))
                        }
                        .frame(height: 177)
                    } else {
                        ForEach(0..<6, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemFill))
                                .frame(width: 118, height: 177)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 177)
        }
    }

    /// Rows load one after another: four parallel requests at launch
    /// sometimes left the later rows waiting forever.
    private func loadAll() async {
        for sort in Self.sorts where rows[sort] == nil {
            await load(sort)
            if Task.isCancelled { return }
        }
    }

    private func load(_ sort: API.Sort) async {
        errors[sort] = nil
        for attempt in 1...2 {
            do {
                let items = try await API.shared.catalog(page: 1, query: nil, sort: sort).items
                withAnimation { rows[sort] = items }
                log("Каталог «\(sort.title)»: \(items.count)")
                return
            } catch is CancellationError {
                return
            } catch let e as URLError where e.code == .cancelled {
                return
            } catch {
                log("Каталог «\(sort.title)», попытка \(attempt): \(error.localizedDescription)")
                if attempt == 2 { errors[sort] = error.localizedDescription }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}
