import SwiftUI

/// Search. The field is in the tab bar (it slides out of the round button);
/// while it is empty the page lists recent searches, each with a cross.
/// The site's rows and collections are in the feed.
struct BrowseView: View {
    @Namespace private var ns
    @State private var query = ""
    @AppStorage(Prefs.Key.feedAdult) private var adult = true

    private var search: SearchState { SearchState.shared }

    var body: some View {
        NavigationStack(path: TabRouter.shared.path(.catalog)) {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if query.isEmpty {
                        if search.recent.isEmpty && popular.isEmpty {
                            ContentUnavailableView("Здесь будут недавние запросы",
                                                   systemImage: "magnifyingglass",
                                                   description: Text("Наберите название тайтла внизу."))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .updateOffered()
                        } else {
                            // Not an empty page: recent searches, then what is
                            // watched most now (the feed's saved top row).
                            ScrollView {
                                VStack(alignment: .leading, spacing: 26) {
                                    if !search.recent.isEmpty { recent }
                                    if !popular.isEmpty { popularRow }
                                }
                                .padding(.vertical, 8)
                            }
                            .tabBarRoom()
                            .updateOffered()
                            .overlay(alignment: .top) {
                                TopFadeBar(color: Color(uiColor: .systemBackground), height: 10)
                            }
                        }
                    } else {
                        AnimeGrid(namespace: ns, load: { [query] page in
                            try await API.shared.catalog(page: page, query: query, sort: nil)
                        }, reloadKey: query)
                        .id(query)
                        .updateOffered()
                        .overlay(alignment: .top) {
                            TopFadeBar(color: Color(uiColor: .systemBackground), height: 10)
                        }
                    }
                }
            }
            // Scrolling the results puts the keyboard away; the field
            // stays in the bar.
            .scrollDismissesKeyboard(.immediately)
            .tabTitle("Поиск")
            .logsScreen("Поиск")
            .task(id: search.text) {
                // Search while typing, after a short pause.
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                let q = search.text.trimmingCharacters(in: .whitespaces)
                if q.count >= 2 || q.isEmpty { query = q }
            }
            .animeDestinations(ns)
        }
    }

    /// Searches sent before, newest first; a tap searches again.
    private var recent: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader("Недавние")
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

    /// The feed's «Топ просмотров» as it was last loaded, without 18+ if
    /// the feed hides them.
    private var popular: [Anime] {
        let list = FeedCache.saved?.rows[.views] ?? []
        return Array(FeedText.withoutRepeats(list)
            .filter { adult || !($0.ageRestriction ?? "").contains("18") }
            .prefix(15))
    }

    private var popularRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Популярное сейчас")
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(popular) { a in
                        CaptionedCover(anime: a, namespace: ns, caption: a.type)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}
