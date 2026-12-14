import SwiftUI

@main
struct AnimeLibApp: App {
    init() {
        log("Запуск \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")), API \(Prefs.apiHost), сайт \(Prefs.site)")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label("Библиотека", systemImage: "books.vertical.fill") }
            BrowseView()
                .tabItem { Label("Каталог", systemImage: "square.grid.2x2.fill") }
            HistoryView()
                .tabItem { Label("История", systemImage: "clock.fill") }
            SearchView()
                .tabItem { Label("Поиск", systemImage: "magnifyingglass") }
            SettingsView()
                .tabItem { Label("Настройки", systemImage: "gear") }
        }
        .task { await Auth.shared.ensureUser() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Store.shared.persist() }
        }
    }
}
