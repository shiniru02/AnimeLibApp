import SwiftUI
import UIKit

@main
struct AnimeLibApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        log("Запуск \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")), API \(Prefs.apiHost), сайт \(Prefs.site)")
        log(WidgetCheck.line)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: AppTab = Prefs.startTab
    /// Tabs opened at least once; they stay alive, like system tabs.
    @State private var visited: Set<AppTab> = [Prefs.startTab]
    /// The keyboard is up (while the search field is out, the bar rides on it).
    @State private var keyboard = false
    /// The bar follows the keyboard: on from the moment search opens until
    /// the keyboard has gone all the way down, so on closing the bar slides
    /// down with the keyboard instead of jumping ahead of it.
    @State private var riding = false
    /// From the moment the keyboard starts to show until it is fully gone.
    @State private var keyboardOnScreen = false
    @State private var safeBottom: CGFloat = 34

    var body: some View {
        // Read here as well, not only inside the bar and the player: after
        // a tab switch they could miss the player opening (the screen never
        // came up, or the bar stayed over it). A new value from here always
        // redraws them.
        let player = NowPlaying.shared.model.map(ObjectIdentifier.init)
        ZStack(alignment: .bottom) {
            pages
            PlayerHost(current: player)
            // Above the player's small window, which rests over it.
            SelectionBarHost(safeBottom: safeBottom, player: player)
                .ignoresSafeArea(.container, edges: .bottom)
            AppTabBar(selection: tab, select: select, player: player)
                .padding(.bottom, riding && keyboard ? 8 : AppTabBar.bottomGap(safeBottom))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                // Stays at the bottom, behind the keyboard; with the search
                // field out it rides on top of the keyboard instead.
                .ignoresSafeArea(riding ? .container : .all, edges: .bottom)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardOnScreen = true
            withAnimation(.easeOut(duration: 0.25)) { keyboard = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.25)) { keyboard = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardOnScreen = false
            if !searching { riding = false }
        }
        .onChange(of: searching) { _, on in
            if on { riding = true } else if !keyboardOnScreen { riding = false }
        }
        .onAppear(perform: measure)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
            // After the layout pass, never during it.
            DispatchQueue.main.async { measure() }
        }
        .task {
            MainWatchdog.shared.start()
            SiteSync.shared.startQueue()
            SyncItems.shared.follow()
            await Auth.shared.ensureUser()
            await KikuSync.shared.ensureProfile()
            KikuSync.shared.flushQueue()
            // The last watched episode is made ready right away, so
            // «Продолжить» on its page starts at once.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            // Not before the other devices' spots are known.
            await ProgressSync.shared.pull(maxAge: 30, within: 3)
            await NowPlaying.shared.prepareLastWatched()
        }
        // Open on two devices at once: what one changes shows up on the other.
        .task(id: scenePhase) {
            while scenePhase == .active, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled else { return }
                if SharedFolder.isDrive, GoogleAuth.shared.isConnected, SiteSync.shared.online {
                    await ProgressSync.shared.pull(maxAge: 20)
                }
            }
        }
        .modifier(NameTranslationHost())
        .modifier(WhatsNewHost())
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                Store.shared.persist()
                Store.shared.finishSaving()
            }
            // Left with the video on: the app may be closed from there.
            if phase == .background { NowPlaying.shared.model?.saveOnLeaving() }
            if phase == .active {
                SiteSync.shared.dropForeignEndings()
                SharedFolder.cloud.recheck()
                Task { await AppUpdate.shared.check() }
                Task { await ProgressSync.shared.pull(returning: true) }
                BackupManager.shared.autoBackupIfDue()
                DownloadManager.shared.removeWatched()
                DownloadManager.shared.findMissingSkips()
                SmartCache.shared.findMissingSkips()
                PiPManager.shared.endOnReturn()
                NowPlaying.shared.model?.returnedToApp()
                SiteSync.shared.flushQueue()
                KikuSync.shared.flushQueue()
            }
            // Also while the notification shade is pulled: the card is
            // ready the moment it shows.
            SystemNowPlaying.shared.setBackground(phase != .active)
        }
    }

    private func measure() {
        let b = PlayerWindow.keyWindow()?.safeAreaInsets.bottom ?? safeBottom
        if b != safeBottom { safeBottom = b }
    }

    private var searching: Bool { SearchState.shared.active }

    private func select(_ t: AppTab) {
        if t == .catalog { SearchState.shared.open() }
        // Tapping the tab you are on takes it back to its first page.
        if t == tab, t != .catalog { TabRouter.shared.popToRoot(t) }
        visited.insert(t)
        TabRouter.shared.tab = t
        tab = t
    }

    /// Room under each page's content for the bar, so lists scroll clear of it.
    private var pages: some View {
        ZStack {
            if visited.contains(.feed) { page(.feed) { FeedView() } }
            if visited.contains(.library) { page(.library) { LibraryView(onScreen: tab == .library) } }
            if visited.contains(.downloads) { page(.downloads) { DownloadsView() } }
            if visited.contains(.settings) { page(.settings) { SettingsView() } }
            if visited.contains(.catalog) { page(.catalog) { BrowseView() } }
        }
    }

    private func page<V: View>(_ t: AppTab, @ViewBuilder _ content: () -> V) -> some View {
        let on = tab == t
        // Each screen keeps room for the tab bar itself (`.tabBarRoom()`).
        return content()
            .opacity(on ? 1 : 0)
            .allowsHitTesting(on)
            .accessibilityHidden(!on)
            .zIndex(on ? 1 : 0)
    }
}
