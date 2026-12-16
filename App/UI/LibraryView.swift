import SwiftUI

/// The account's lists on AnimeLib ("Смотрю", "В планах", …) with folder chips on top.
struct LibraryView: View {
    @Namespace private var ns
    @State private var folders: [BookmarkFolder] = []
    @AppStorage("libraryFolder") private var savedFolder = -1
    @State private var selected: Int?
    @State private var error: String?
    @State private var editing = false

    private var auth: Auth { Auth.shared }

    var body: some View {
        NavigationStack(path: TabRouter.shared.path(.library)) {
            VStack(alignment: .leading, spacing: 0) {
                FeedPageHeader("Библиотека") {
                    if auth.isLoggedIn, !folders.isEmpty {
                        Button("Изменить") { editing = true }
                            .font(.body.weight(.medium))
                    }
                }
                .padding(.bottom, 6)
                Group {
                    if !auth.isLoggedIn {
                        LoginPrompt()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let error, folders.isEmpty {
                        ErrorView(message: error) { Task { await loadFolders() } }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let selected, let userId = auth.userId {
                        VStack(spacing: 0) {
                            folderBar
                            AnimeGrid(namespace: ns, load: { page in
                                try await API.shared.bookmarks(userId: userId, folder: selected, page: page)
                            }, reloadKey: "\(userId)-\(selected)")
                            .id(selected)
                            .transition(.opacity)
                            .overlay(alignment: .top) {
                                TopFadeBar(color: Color(uiColor: .systemBackground), height: 10)
                            }
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .animeDestinations(ns)
            .animation(.default, value: selected)
        }
        .task(id: auth.userId) { await loadFolders() }
        .sheet(isPresented: $editing, onDismiss: { Task { await loadFolders() } }) {
            ListsEditor()
        }
    }

    /// Aidoku-style slider of the account's own lists, with their counts.
    private var folderBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(folders) { f in
                        Button {
                            selected = f.id
                            savedFolder = f.id
                            withAnimation { proxy.scrollTo(f.id, anchor: .center) }
                        } label: {
                            HStack(spacing: 6) {
                                Text(f.name)
                                if let c = f.count {
                                    Text("\(c)")
                                        .foregroundStyle(selected == f.id ? Color.white.opacity(0.75) : Color.secondary)
                                }
                            }
                        }
                        .buttonStyle(FolderChipStyle(selected: selected == f.id))
                        .id(f.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .onAppear {
                if let selected { proxy.scrollTo(selected, anchor: .center) }
            }
        }
    }

    private func loadFolders() async {
        guard auth.isLoggedIn else { return }
        await auth.ensureUser()
        guard let userId = auth.userId else {
            error = "Не удалось узнать ваш профиль. Попробуйте выйти и войти снова."
            return
        }
        do {
            let fetched = try await API.shared.folders(userId: userId).filter { $0.id != BookmarkFolder.allId }
            ListFolders.cached = ListFolders.sorted(fetched)
            // «Все» moves and hides like any list.
            let hidden = ListFolders.hidden
            let withAll = ListFolders.sorted([ListFolders.all(fetched)] + fetched)
            folders = withAll.filter { !hidden.contains($0.id) }
            let lists = folders.filter { $0.id != BookmarkFolder.allId }
            let all = ListFolders.all(fetched)
            if selected == nil || !folders.contains(where: { $0.id == selected }) {
                selected = folders.contains(where: { $0.id == savedFolder }) ? savedFolder : lists.first?.id ?? all.id
            }
            error = folders.isEmpty ? "Списков пока нет." : nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Chip like Aidoku's source tabs: filled accent when picked, dark capsule otherwise.
struct FolderChipStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background {
                if selected {
                    Capsule().fill(Color.accentColor)
                } else {
                    Capsule().fill(Color(uiColor: .secondarySystemFill))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                }
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.snappy(duration: 0.2), value: selected)
    }
}

/// «Изменить» in the library: the lists' order and which ones the app
/// shows; new lists, and removing the user's own, go to the site.
struct ListsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [BookmarkFolder] = ListFolders.sorted([ListFolders.all(ListFolders.cached)] + ListFolders.cached)
    @State private var hidden: Set<Int> = ListFolders.hidden
    @State private var askName = false
    @State private var newName = ""
    @State private var removing: BookmarkFolder?
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                // Hold a row and drag to move it; swipe a list of your own to delete it.
                ForEach(folders) { f in
                    row(f)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !ListFolders.isBuiltIn(f) {
                                Button("Удалить") { removing = f }
                                    .tint(.red)
                            }
                        }
                }
                .onMove { from, to in
                    folders.move(fromOffsets: from, toOffset: to)
                    ListFolders.order = folders.map(\.id)
                    ListFolders.cached = folders.filter { $0.id != BookmarkFolder.allId }
                }
                Button {
                    newName = ""
                    askName = true
                } label: {
                    Label("Новый список…", systemImage: "plus")
                }
                .disabled(busy)
            }
            .listStyle(.plain)
            .navigationTitle("Списки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .task {
                let fresh = await ListFolders.load(force: true)
                if !fresh.isEmpty { folders = ListFolders.sorted([ListFolders.all(fresh)] + fresh) }
            }
            .alert("Новый список", isPresented: $askName) {
                TextField("Название", text: $newName)
                Button("Отмена", role: .cancel) {}
                Button("Создать") { create() }
            } message: {
                Text("Список появится и на сайте.")
            }
            .alert("Удалить список «\(removing?.name ?? "")»?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } })) {
                Button("Отмена", role: .cancel) { removing = nil }
                Button("Удалить", role: .destructive) { if let f = removing { delete(f) } }
            } message: {
                Text("Список удалится на сайте, тайтлы из него пропадут из ваших списков.")
            }
            .alert("Не получилось", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
    }

    private func row(_ f: BookmarkFolder) -> some View {
        let shown = !hidden.contains(f.id)
        return HStack(spacing: 12) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
            Text(f.name)
                .foregroundStyle(shown ? Color.primary : Color.secondary)
            Spacer()
            if let c = f.count {
                Text("\(c)").foregroundStyle(.secondary).monospacedDigit()
            }
            Button {
                if shown { hidden.insert(f.id) } else { hidden.remove(f.id) }
                ListFolders.hidden = hidden
            } label: {
                Image(systemName: shown ? "eye.fill" : "eye.slash")
                    .font(.body)
                    .foregroundStyle(shown ? Color.accentColor : Color.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(shown ? "Скрыть в приложении" : "Показывать в приложении")
        }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let f = try await API.shared.createFolder(name: name)
                log("Сайт: создан список «\(f.name)» (\(f.id))")
                var fresh = await ListFolders.load(force: true)
                if !fresh.contains(f) { fresh.append(f) }
                ListFolders.cached = fresh
                folders = ListFolders.sorted([ListFolders.all(fresh)] + fresh)
            } catch {
                problem = "Сайт: \(error.localizedDescription)"
            }
        }
    }

    private func delete(_ f: BookmarkFolder) {
        removing = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await API.shared.deleteFolder(f.id)
                log("Сайт: удалён список «\(f.name)» (\(f.id))")
                withAnimation { folders.removeAll { $0.id == f.id } }
                ListFolders.cached = folders.filter { $0.id != BookmarkFolder.allId }
            } catch {
                problem = "Сайт: \(error.localizedDescription)"
            }
        }
    }
}
