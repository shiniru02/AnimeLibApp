import SwiftUI

/// The account's lists on AnimeLib ("Смотрю", "В планах", …) with folder chips on top.
struct LibraryView: View {
    @Namespace private var ns
    @State private var folders: [BookmarkFolder] = []
    @AppStorage("libraryFolder") private var savedFolder = -1
    @State private var selected: Int?
    @State private var error: String?

    private var auth: Auth { Auth.shared }

    var body: some View {
        NavigationStack(path: TabRouter.shared.path(.library)) {
            VStack(alignment: .leading, spacing: 0) {
                FeedPageHeader("Библиотека")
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
            let lists = try await API.shared.folders(userId: userId)
            let counts = lists.compactMap(\.count)
            let all = BookmarkFolder(id: BookmarkFolder.allId, name: "Все",
                                     count: counts.isEmpty ? nil : counts.reduce(0, +))
            folders = [all] + lists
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
