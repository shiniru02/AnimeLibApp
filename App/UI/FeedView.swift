import SwiftUI

/// The feed: what's new and popular on the site, and its collections.
/// The rows used to live on the search page.
struct FeedView: View {
    @Namespace private var ns
    @State private var rows: [API.Sort: [Anime]] = [:]
    @State private var errors: [API.Sort: String] = [:]
    /// nil: not asked yet; empty: the site gave none we could read (row hidden).
    @State private var collections: [FeedCollection]?

    private static let sorts: [API.Sort] = [.last_episode_at, .views, .rate_avg, .created_at]

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        Text("Лента")
                            .font(.largeTitle.bold())
                            .padding(.horizontal, 16)
                            .padding(.top, 2)
                            .padding(.bottom, -10)
                        ForEach(Array(Self.sorts.enumerated()), id: \.element) { i, sort in
                            row(sort)
                            // The collections come after the first two rows.
                            if i == 1, let collections, !collections.isEmpty {
                                collectionsRow(collections)
                            }
                        }
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 84)
                }
                .refreshable {
                    rows = [:]
                    collections = nil
                    await loadAll()
                }
                .overlay(alignment: .top) {
                    let top = geo.safeAreaInsets.top
                    LinearGradient(
                        stops: [
                            .init(color: Color(uiColor: .systemBackground), location: 0),
                            .init(color: Color(uiColor: .systemBackground), location: 0.78),
                            .init(color: Color(uiColor: .systemBackground).opacity(0), location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: top + 12)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .animeDestinations(ns)
            .navigationDestination(for: FeedCollection.self) { c in
                AnimeGridScreen(title: c.name, namespace: ns) { page in
                    guard page == 1 else { return ([], false) }
                    return (try await API.shared.collection(c.id), false)
                }
                .toolbar(.visible, for: .navigationBar)
            }
        }
        .task { await loadAll() }
    }

    // MARK: Rows

    private func header<V: Hashable>(_ title: String, value: V) -> some View {
        NavigationLink(value: value) {
            HStack(spacing: 4) {
                Text(title)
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
    }

    private func row(_ sort: API.Sort) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(sort.title, value: CatalogRoute(sort: sort))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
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

    private func collectionsRow(_ list: [FeedCollection]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Подборки")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(list) { c in
                        NavigationLink(value: c) {
                            CollectionCard(collection: c)
                        }
                        .buttonStyle(DarkOverlayButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .transition(.opacity)
    }

    // MARK: Loading

    /// Rows load one after another: four parallel requests at launch
    /// sometimes left the later rows waiting forever.
    private func loadAll() async {
        for (i, sort) in Self.sorts.enumerated() where rows[sort] == nil {
            await load(sort)
            if Task.isCancelled { return }
            if i == 1, collections == nil { await loadCollections() }
        }
        if collections == nil { await loadCollections() }
    }

    private func load(_ sort: API.Sort) async {
        errors[sort] = nil
        for attempt in 1...2 {
            do {
                let items = try await API.shared.catalog(page: 1, query: nil, sort: sort).items
                withAnimation { rows[sort] = items }
                log("Лента «\(sort.title)»: \(items.count)")
                return
            } catch is CancellationError {
                return
            } catch let e as URLError where e.code == .cancelled {
                return
            } catch {
                log("Лента «\(sort.title)», попытка \(attempt): \(error.localizedDescription)")
                if attempt == 2 { errors[sort] = error.localizedDescription }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func loadCollections() async {
        do {
            let list = try await API.shared.collections()
            log("Подборки: \(list.count)")
            withAnimation { collections = list }
        } catch is CancellationError {
            return
        } catch {
            log("Подборки: \(error.localizedDescription)")
            collections = []
        }
    }
}

/// A collection's card: three covers fanned out, the name and the count.
private struct CollectionCard: View {
    let collection: FeedCollection

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemBackground))
                ForEach(Array(collection.covers.prefix(3).enumerated()), id: \.offset) { i, url in
                    CoverView(url: url)
                        .frame(width: 84, height: 116)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                        .offset(x: 14 + CGFloat(i) * 72)
                        .zIndex(Double(3 - i))
                }
                if collection.covers.isEmpty {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: 250, height: 140)
            Text(collection.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let n = collection.count {
                Text(Self.titles(n))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 250, alignment: .leading)
    }

    static func titles(_ n: Int) -> String {
        let d = n % 10, h = n % 100
        if d == 1 && h != 11 { return "\(n) тайтл" }
        if (2...4).contains(d) && !(12...14).contains(h) { return "\(n) тайтла" }
        return "\(n) тайтлов"
    }
}
