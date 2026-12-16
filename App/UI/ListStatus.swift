import SwiftUI

/// The title's list («Смотрю», «Просмотрено», …): the button shows it, the
/// menu moves the title on the site and in Kiku at once.
struct ListStatusButton: View {
    let anime: Anime
    @State private var folders: [BookmarkFolder] = ListFolders.cached
    @State private var busy = false
    @State private var problem: String?
    @State private var askName = false
    @State private var newName = ""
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
                ForEach(folders.filter { !ListFolders.hidden.contains($0.id) || $0.id == current }) { f in
                    Button { move(to: f) } label: {
                        if f.id == current { Label(f.name, systemImage: "checkmark") } else { Text(f.name) }
                    }
                }
                Divider()
                Button { newName = ""; askName = true } label: {
                    Label("Новый список…", systemImage: "plus")
                }
                if current != nil {
                    Button(role: .destructive) { remove() } label: {
                        Label("Убрать из списков", systemImage: "bookmark.slash")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: current == nil ? "bookmark" : "bookmark.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(currentName ?? "В список")
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }
            .menuStyle(.button)
            .buttonStyle(CapsuleButtonStyle())
            .disabled(busy)
            .task {
                if folders.isEmpty { folders = await ListFolders.load() }
                await sync.refreshIfStale(anime.slug)
            }
            .alert("Новый список", isPresented: $askName) {
                TextField("Название", text: $newName)
                Button("Отмена", role: .cancel) {}
                Button("Создать и добавить") { create() }
            } message: {
                Text("Список появится и на сайте.")
            }
            .alert("Не получилось", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
    }

    /// A new list on the site, with this title put in it.
    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let f = try await API.shared.createFolder(name: name)
                log("Сайт: создан список «\(f.name)» (\(f.id))")
                folders = await ListFolders.load(force: true)
                if !folders.contains(f) { folders.append(f); ListFolders.cached = folders }
                move(to: f)
            } catch {
                problem = "Сайт: \(error.localizedDescription)"
            }
        }
    }

    private func remove() {
        busy = true
        Task {
            defer { busy = false }
            var failed: [String] = []
            do { try await sync.removeFromLists(anime) } catch { failed.append("Сайт: \(error.localizedDescription)") }
            if KikuSync.shared.isConnected {
                do { try await KikuSync.shared.removeFromList(anime: anime) } catch { failed.append("Kiku: \(error.localizedDescription)") }
            }
            if !failed.isEmpty {
                log("Убрать из списков: " + failed.joined(separator: "; "))
                problem = failed.joined(separator: "\n")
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

    static func load(force: Bool = false) async -> [BookmarkFolder] {
        if !cached.isEmpty, !force { return cached }
        guard let userId = Auth.shared.userId,
              let all = try? await API.shared.folders(userId: userId) else { return cached }
        cached = sorted(all.filter { $0.id != BookmarkFolder.allId })
        return cached
    }

    // The order and the hidden lists are the app's own; the site keeps its lists.
    private static let orderKey = "listOrder"
    private static let hiddenKey = "listHidden"

    static var order: [Int] {
        get { UserDefaults.standard.array(forKey: orderKey) as? [Int] ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: orderKey) }
    }

    static var hidden: Set<Int> {
        get { Set(UserDefaults.standard.array(forKey: hiddenKey) as? [Int] ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: hiddenKey) }
    }

    /// In the order set in the app; new lists at the end, as the site gives them.
    static func sorted(_ list: [BookmarkFolder]) -> [BookmarkFolder] {
        let o = order
        return list.enumerated().sorted { a, b in
            let ia = o.firstIndex(of: a.element.id) ?? o.count + a.offset
            let ib = o.firstIndex(of: b.element.id) ?? o.count + b.offset
            return ia < ib
        }.map(\.element)
    }

    /// The lists every account has on AnimeLib, and «Все»; only the user's own can go.
    static func isBuiltIn(_ f: BookmarkFolder) -> Bool {
        f.id == BookmarkFolder.allId || (1...5).contains(f.id) || (21...27).contains(f.id)
    }

    /// The library's «Все»: every list at once, with their sum.
    static func all(_ lists: [BookmarkFolder]) -> BookmarkFolder {
        let counts = lists.compactMap(\.count)
        return BookmarkFolder(id: BookmarkFolder.allId, name: "Все", count: counts.isEmpty ? nil : counts.reduce(0, +))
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
