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
                VStack(alignment: .leading, spacing: 24) {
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
        .task { if rows.count < sorts.count { await loadAll() } }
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
        for sort in sorts where rows[sort] == nil {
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
