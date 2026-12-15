import SwiftUI

/// The title's list («Смотрю», «Просмотрено», …): the button shows it, the
/// menu moves the title on the site and in Kiku at once.
struct ListStatusButton: View {
    let anime: Anime
    @State private var folders: [BookmarkFolder] = ListFolders.cached
    @State private var busy = false
    @State private var problem: String?
    private var sync = SiteSync.shared
    private var auth = Auth.shared

    init(anime: Anime) { self.anime = anime }

    private var current: Int? { sync.bookmarks[anime.slug]?.status }
    private var currentName: String? {
        guard let current else { return nil }
        return folders.first { $0.id == current }?.name
    }

    var body: some View {
        if auth.isLoggedIn {
            Menu {
                ForEach(folders) { f in
                    Button { move(to: f) } label: {
                        if f.id == current { Label(f.name, systemImage: "checkmark") } else { Text(f.name) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: current == nil ? "bookmark" : "bookmark.fill")
                    }
                    Text(currentName ?? "В список")
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 10)
            }
            .menuStyle(.button)
            .buttonStyle(ActionButtonStyle())
            .disabled(busy)
            .task {
                if folders.isEmpty { folders = await ListFolders.load() }
                await sync.refreshIfStale(anime.slug)
            }
            .alert("Не получилось", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
    }

    private func move(to f: BookmarkFolder) {
        guard f.id != current else { return }
        busy = true
        Task {
            defer { busy = false }
            var failed: [String] = []
            do {
                try await sync.moveToList(anime, status: f.id)
            } catch {
                failed.append("Сайт: \(error.localizedDescription)")
            }
            if KikuSync.shared.isConnected, let kiku = ListFolders.kikuStatus(f.name) {
                do {
                    try await KikuSync.shared.setListStatus(anime: anime, status: kiku)
                } catch {
                    failed.append("Kiku: \(error.localizedDescription)")
                }
            }
            if !failed.isEmpty {
                log("Перенос в «\(f.name)»: " + failed.joined(separator: "; "))
                problem = failed.joined(separator: "\n")
            }
        }
    }
}

/// The account's anime lists on the site, asked once per launch.
@MainActor
enum ListFolders {
    static var cached: [BookmarkFolder] = []

    static func load() async -> [BookmarkFolder] {
        if !cached.isEmpty { return cached }
        guard let userId = Auth.shared.userId,
              let all = try? await API.shared.folders(userId: userId) else { return [] }
        cached = all.filter { $0.id != BookmarkFolder.allId }
        return cached
    }

    /// The same list on Kiku, by the site's name for it.
    static func kikuStatus(_ name: String) -> String? {
        let n = name.lowercased()
        if n.contains("пересматр") { return "rewatching" }
        if n.contains("смотрю") { return "watching" }
        if n.contains("просмотрен") { return "completed" }
        if n.contains("заплан") || n.contains("в планах") || n.contains("анонс") { return "planned" }
        if n.contains("отлож") { return "paused" }
        if n.contains("брош") { return "dropped" }
        return nil
    }
}
