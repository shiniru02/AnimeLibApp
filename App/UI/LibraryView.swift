import SwiftUI

/// The account's lists on AnimeLib ("Смотрю", "В планах", …) with folder chips on top.
struct LibraryView: View {
    @Namespace private var ns
    @State private var folders: [BookmarkFolder] = []
    @State private var selected: Int?
    @State private var error: String?

    private var auth: Auth { Auth.shared }

    var body: some View {
        NavigationStack {
            Group {
                if !auth.isLoggedIn {
                    LoginPrompt()
                } else if let error, folders.isEmpty {
                    ErrorView(message: error) { Task { await loadFolders() } }
                } else if let selected, let userId = auth.userId {
                    VStack(spacing: 0) {
                        folderBar
                        AnimeGrid(namespace: ns, load: { page in
                            try await API.shared.bookmarks(userId: userId, folder: selected, page: page)
                        }, reloadKey: "\(userId)-\(selected)")
                        .id(selected)
                        .transition(.opacity)
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Библиотека")
            .animeDestinations(ns)
            .animation(.default, value: selected)
        }
        .task(id: auth.userId) { await loadFolders() }
    }

    private var folderBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(folders) { f in
                    Button {
                        selected = f.id
                    } label: {
                        HStack(spacing: 4) {
                            Text(f.name)
                            if let c = f.count {
                                Text("\(c)").foregroundStyle(selected == f.id ? Color.white.opacity(0.8) : Color.secondary)
                            }
                        }
                    }
                    .buttonStyle(ChipButtonStyle(selected: selected == f.id))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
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
            folders = try await API.shared.folders(userId: userId)
            if selected == nil || !folders.contains(where: { $0.id == selected }) {
                selected = folders.first?.id
            }
            error = folders.isEmpty ? "Списков пока нет." : nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
