import SwiftUI

/// Catalog with search. The search field is in the tab bar (it slides out
/// of the round button); here the results come in place of the catalog
/// rows, with recent searches over the rows while the field is empty.
struct BrowseView: View {
    @Namespace private var ns
    @State private var rows: [API.Sort: [Anime]] = [:]
    @State private var errors: [API.Sort: String] = [:]
    @State private var query = ""

    private static let sorts: [API.Sort] = [.views, .last_episode_at, .rate_avg, .created_at]

    private var search: SearchState { SearchState.shared }

    var body: some View {
        NavigationStack {
            Group {
                if query.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if search.active && !search.recent.isEmpty {
                                recent
                            }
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
            // Scrolling the results puts the keyboard away; the field
            // stays in the bar.
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Поиск")
            .task(id: search.text) {
                // Search while typing, after a short pause.
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                let q = search.text.trimmingCharacters(in: .whitespaces)
                if q.count >= 2 || q.isEmpty { query = q }
            }
            .animeDestinations(ns)
        }
        .task { if rows.count < Self.sorts.count { await loadAll() } }
    }

    /// Searches sent before, newest first; a tap searches again.
    private var recent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Недавние")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
            ForEach(search.recent, id: \.self) { q in
                HStack(spacing: 10) {
                    Button { SearchState.shared.text = q } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(.secondary)
                            Text(q)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button { withAnimation { SearchState.shared.forget(q) } } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Убрать «\(q)» из недавних")
                }
                Divider()
            }
        }
        .padding(.horizontal, 16)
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
