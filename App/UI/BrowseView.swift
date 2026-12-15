import SwiftUI

/// Search. The field is in the tab bar (it slides out of the round button);
/// while it is empty the page lists recent searches, each with a cross.
/// The site's rows and collections are in the feed.
struct BrowseView: View {
    @Namespace private var ns
    @State private var query = ""

    private var search: SearchState { SearchState.shared }

    var body: some View {
        NavigationStack(path: TabRouter.shared.path(.catalog)) {
            VStack(alignment: .leading, spacing: 0) {
                FeedPageHeader("Поиск")
                    .padding(.bottom, 6)
                Group {
                    if query.isEmpty {
                        if search.recent.isEmpty {
                            ContentUnavailableView("Здесь будут недавние запросы",
                                                   systemImage: "magnifyingglass",
                                                   description: Text("Наберите название тайтла внизу."))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                recent
                                    .padding(.vertical, 8)
                                    .padding(.bottom, 84)
                            }
                            .overlay(alignment: .top) {
                                TopFadeBar(color: Color(uiColor: .systemBackground), height: 10)
                            }
                        }
                    } else {
                        AnimeGrid(namespace: ns, load: { [query] page in
                            try await API.shared.catalog(page: page, query: query, sort: nil)
                        }, reloadKey: query)
                        .id(query)
                        .overlay(alignment: .top) {
                            TopFadeBar(color: Color(uiColor: .systemBackground), height: 10)
                        }
                    }
                }
            }
            // Scrolling the results puts the keyboard away; the field
            // stays in the bar.
            .scrollDismissesKeyboard(.immediately)
            .toolbar(.hidden, for: .navigationBar)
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
}
