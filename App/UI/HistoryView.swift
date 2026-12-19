import SwiftUI

/// Watched titles grouped by day, as in Aidoku's history, on a page of
/// its own.
struct HistoryView: View {
    @Namespace private var ns

    var body: some View {
        NavigationStack {
            HistoryList(ns: ns)
                .animeDestinations(ns)
        }
    }
}

/// The history itself, for a navigation stack that is already there (it
/// opens from Settings).
struct HistoryList: View {
    let ns: Namespace.ID
    @State private var confirmClear = false

    private var store: Store { Store.shared }

    private struct DayGroup: Identifiable {
        let day: Date
        let entries: [HistoryEntry]
        var id: Date { day }
    }

    private var groups: [DayGroup] {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: store.history) { cal.startOfDay(for: $0.updated) }
        return grouped.keys.sorted(by: >).map { day in
            DayGroup(day: day, entries: (grouped[day] ?? []).sorted { $0.updated > $1.updated })
        }
    }

    var body: some View {
            Group {
                if store.history.isEmpty {
                    ContentUnavailableView("История пуста", systemImage: "clock",
                                           description: Text("Здесь появятся аниме, которые вы смотрели."))
                } else {
                    List {
                        ForEach(groups) { group in
                            Section(dayTitle(group.day)) {
                                ForEach(group.entries) { entry in
                                    NavigationLink(value: entry.anime) {
                                        HistoryRow(entry: entry)
                                            .zoomSource(entry.slug, in: ns)
                                    }
                                    .swipeActions {
                                        Button(role: .destructive) {
                                            withAnimation { store.removeHistory(entry.slug) }
                                        } label: {
                                            Label("Удалить", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .tabBarRoom()
            .navigationTitle("История")
            .navigationBarShown()
            .logsScreen("История")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !store.history.isEmpty {
                        Button("Очистить") { confirmClear = true }
                    }
                }
            }
            .confirmationDialog("Очистить всю историю просмотра?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Очистить", role: .destructive) { withAnimation { store.clearHistory() } }
            } message: {
                if SharedFolder.isChosen { Text("Она очистится и на других устройствах с общей папкой.") }
            }
    }

    private func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Сегодня" }
        if cal.isDateInYesterday(day) { return "Вчера" }
        return day.formatted(.dateTime.day().month(.wide).year().locale(.ru))
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(spacing: 12) {
            CoverView(url: URL.lib(entry.cover))
                .frame(width: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.cardTitle)
                    .lineLimit(2)
                Text("\(entry.episodeLabel) · \(entry.updated.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(.ru)))")
                    .font(.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                ProgressView(value: entry.fraction)
                    .tint(.accentColor)
            }
        }
        .padding(.vertical, 4)
    }
}
