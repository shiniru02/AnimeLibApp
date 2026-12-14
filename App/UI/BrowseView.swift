import SwiftUI

/// Catalog home: a row per listing, each opens the full grid.
struct BrowseView: View {
    @Namespace private var ns
    @State private var rows: [API.Sort: [Anime]] = [:]
    @State private var errors: [API.Sort: String] = [:]

    private let sorts: [API.Sort] = [.views, .last_episode_at, .rate_avg, .created_at]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(sorts) { sort in
                        row(sort)
                    }
                }
                .padding(.vertical, 8)
            }
            .navigationTitle("Каталог")
            .refreshable { await loadAll() }
            .animeDestinations(ns)
        }
        .task { if rows.isEmpty { await loadAll() } }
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
                LazyHStack(spacing: 12) {
                    if let items = rows[sort] {
                        ForEach(items) { anime in
                            AnimeLink(anime: anime, namespace: ns)
                                .frame(width: 118)
                        }
                    } else if let error = errors[sort] {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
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

    private func loadAll() async {
        await withTaskGroup(of: (API.Sort, Result<[Anime], Error>).self) { group in
            for sort in sorts {
                group.addTask {
                    do {
                        return (sort, .success(try await API.shared.catalog(page: 1, query: nil, sort: sort).items))
                    } catch {
                        return (sort, .failure(error))
                    }
                }
            }
            for await (sort, result) in group {
                switch result {
                case .success(let items):
                    withAnimation { rows[sort] = items }
                    errors[sort] = nil
                case .failure(let error):
                    errors[sort] = error.localizedDescription
                }
            }
        }
    }
}
