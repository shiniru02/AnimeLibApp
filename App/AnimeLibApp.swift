import SwiftUI

@main
struct AnimeLibApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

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
    @State private var tab: AppTab = .library
    /// Tabs opened at least once; they stay alive, like system tabs.
    @State private var visited: Set<AppTab> = [.library]
    @State private var searchRequest = 0
    @State private var safeBottom: CGFloat = 34

    var body: some View {
        ZStack(alignment: .bottom) {
            pages
            PlayerHost()
            AppTabBar(selection: tab, select: select)
                .padding(.bottom, AppTabBar.bottomGap(safeBottom))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                // Stays at the bottom, also behind the keyboard.
                .ignoresSafeArea(.all, edges: .bottom)
        }
        .onAppear(perform: measure)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
            // After the layout pass, never during it.
            DispatchQueue.main.async { measure() }
        }
        .task {
            MainWatchdog.shared.start()
            SiteSync.shared.startQueue()
            await Auth.shared.ensureUser()
            // The last watched episode is made ready right away, so
            // «Продолжить» on its page starts at once.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await NowPlaying.shared.prepareLastWatched()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Store.shared.persist() }
            if phase == .active {
                PiPManager.shared.endOnReturn()
                SiteSync.shared.flushQueue()
            }
            if phase == .background { SystemNowPlaying.shared.setBackground(true) }
            if phase == .active { SystemNowPlaying.shared.setBackground(false) }
        }
    }

    private func measure() {
        let b = PlayerWindow.keyWindow()?.safeAreaInsets.bottom ?? safeBottom
        if b != safeBottom { safeBottom = b }
    }

    private func select(_ t: AppTab) {
        if t == .catalog, tab == .catalog { searchRequest += 1 }
        visited.insert(t)
        tab = t
    }

    /// Room under each page's content for the bar, so lists scroll clear of it.
    private var barInset: CGFloat {
        AppTabBar.height + AppTabBar.bottomGap(safeBottom) - safeBottom + 8
    }

    private var pages: some View {
        ZStack {
            if visited.contains(.library) { page(.library) { LibraryView() } }
            if visited.contains(.downloads) { page(.downloads) { DownloadsView() } }
            if visited.contains(.history) { page(.history) { HistoryView() } }
            if visited.contains(.settings) { page(.settings) { SettingsView() } }
            if visited.contains(.catalog) { page(.catalog) { BrowseView(focusRequest: searchRequest) } }
        }
    }

    private func page<V: View>(_ t: AppTab, @ViewBuilder _ content: () -> V) -> some View {
        let on = tab == t
        return content()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: barInset).allowsHitTesting(false)
            }
            .opacity(on ? 1 : 0)
            .allowsHitTesting(on)
            .accessibilityHidden(!on)
            .zIndex(on ? 1 : 0)
    }
}
