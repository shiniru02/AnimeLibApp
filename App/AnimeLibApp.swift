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
        ZStack {
            tabs
            PlayerHost()
        }
        .task {
            MainWatchdog.shared.start()
            await Auth.shared.ensureUser()
            // The last watched episode is made ready right away, so
            // «Продолжить» on its page starts at once.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await NowPlaying.shared.prepareLastWatched()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Store.shared.persist() }
            if phase == .active { PiPManager.shared.endOnReturn() }
        }
    }

    private var tabs: some View {
        TabView {
            Tab("Библиотека", systemImage: "books.vertical.fill") { LibraryView() }
            Tab("Каталог", systemImage: "square.grid.2x2.fill") { BrowseView() }
            Tab("История", systemImage: "clock.fill") { HistoryView() }
            Tab("Настройки", systemImage: "gear") { SettingsView() }
            // On iOS 26 the search tab sits apart from the others, as in system apps.
            Tab("Поиск", systemImage: "magnifyingglass", role: .search) { SearchView() }
        }
        .modifier(GlassTabBar())
    }
}

/// iOS 26: the Liquid Glass tab bar shrinks while scrolling down, like in Aidoku.
private struct GlassTabBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}
