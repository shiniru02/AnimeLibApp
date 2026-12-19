import SwiftUI

enum AppTab: String, Hashable {
    case feed, library, downloads, settings, catalog

    /// What Settings offers for «Вкладка при запуске».
    static let startChoices: [AppTab] = [.feed, .library, .downloads]

    var title: String {
        switch self {
        case .feed: return "Лента"
        case .library: return "Библиотека"
        case .downloads: return "Скачанное"
        case .settings: return "Настройки"
        case .catalog: return "Поиск"
        }
    }
}

/// The app's own tab bar: taller than the system one, with a label under
/// each icon, and search in a round button on its own. Pressed, the round
/// button stretches into the search field, the tabs slide away and a close
/// button comes in on the right.
/// Being the app's own view, it lies over the mini player (the system tab
/// bar can't do that without breaking the app), and it slides away while
/// the player is open, following the swipe.
struct AppTabBar: View {
    static let height: CGFloat = 64
    static let fieldHeight: CGFloat = 54
    static let itemWidth: CGFloat = 69
    /// Space under the bar, measured from the screen's edge.
    static func bottomGap(_ safeBottom: CGFloat) -> CGFloat { max(safeBottom - 12, 10) }

    let selection: AppTab
    let select: (AppTab) -> Void
    /// The open player, from the root view.
    let player: ObjectIdentifier?
    @Namespace private var ns
    @FocusState private var fieldFocused: Bool

    private struct Item: Identifiable {
        let tab: AppTab
        let title: String
        let icon: String
        var id: AppTab { tab }
    }

    private static let tabs: [Item] = [
        Item(tab: .feed, title: "Лента", icon: "rectangle.grid.1x2.fill"),
        Item(tab: .library, title: "Библиотека", icon: "books.vertical.fill"),
        Item(tab: .downloads, title: "Скачанное", icon: "arrow.down.circle.fill"),
        Item(tab: .settings, title: "Настройки", icon: "gearshape.fill"),
    ]

    var body: some View {
        let searching: Bool = SearchState.shared.active
        HStack(spacing: 10) {
            if !searching {
                HStack(spacing: 0) {
                    ForEach(Self.tabs) { t in
                        item(t.tab, title: t.title, icon: t.icon)
                    }
                }
                .padding(.horizontal, 5)
                .frame(height: Self.height)
                .glass(Capsule())
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            searchButton(searching)
            if searching {
                Button {
                    fieldFocused = false
                    SearchState.shared.close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.primary)
                        .frame(width: Self.fieldHeight, height: Self.fieldHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glass(Circle())
                .accessibilityLabel("Закрыть поиск")
                .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 14)
        .animation(.spring(duration: 0.42, bounce: 0), value: searching)
        .modifier(TabBarHiding(player: player))
        .sensoryFeedback(.selection, trigger: selection)
    }

    /// The round button, or the field it turns into.
    private func searchButton(_ searching: Bool) -> some View {
        ZStack {
            if searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("Название тайтла", text: Bindable(SearchState.shared).text)
                        .font(.system(size: 17))
                        .focused($fieldFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit { SearchState.shared.remember(SearchState.shared.text) }
                        .onAppear { callKeyboard() }
                        .onChange(of: SearchState.shared.focusRequest) { _, _ in callKeyboard() }
                    if !SearchState.shared.text.isEmpty {
                        Button { SearchState.shared.text = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 17))
                                .foregroundStyle(.secondary)
                                .frame(width: 30, height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Стереть")
                    }
                }
                .padding(.leading, 18)
                .padding(.trailing, 10)
                .transition(.opacity)
            } else {
                Button { select(.catalog) } label: {
                    label(title: "Поиск", icon: "magnifyingglass", on: selection == .catalog)
                        .frame(width: Self.height, height: Self.height)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Поиск")
                .accessibilityIdentifier("tab.catalog")
                .transition(.opacity)
            }
        }
        .frame(width: searching ? nil : Self.height, height: searching ? Self.fieldHeight : Self.height)
        .frame(maxWidth: searching ? .infinity : Self.height)
        .glass(Capsule())
    }

    /// Brings the keyboard up every time search opens, however quickly it
    /// was closed and opened again. Focus is dropped first: after a quick
    /// close it may still read as focused, and setting it again did nothing.
    private func callKeyboard() {
        fieldFocused = false
        for delay in [0.05, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard SearchState.shared.active, !fieldFocused else { return }
                fieldFocused = true
            }
        }
    }

    private func item(_ tab: AppTab, title: String, icon: String) -> some View {
        let on = selection == tab
        return Button { select(tab) } label: {
            label(title: title, icon: icon, on: on)
                .overlay(alignment: .topTrailing) {
                    if tab == .downloads { DownloadsBadge() }
                }
                // As wide as a label needs, so the bar is a compact
                // capsule in the middle, not the whole width of the screen.
                // At least the usual width, wider when the label needs it,
                // so the chosen pill always holds its whole label.
                .padding(.horizontal, 8)
                .frame(minWidth: Self.itemWidth)
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: Self.height - 10)
                .background {
                    if on {
                        // Filled with the accent and white on it, as the
                        // app's chosen buttons are: a purple label on the
                        // see-through bar got lost over purple posters.
                        Capsule()
                            .fill(Color.accentColor)
                            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                            .matchedGeometryEffect(id: "selected", in: ns)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("tab.\(tab.rawValue)")
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(.spring(duration: 0.3, bounce: 0.15), value: selection)
    }

    private func label(title: String, icon: String, on: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .frame(height: 24)
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(on ? Color.white : Color.primary)
    }
}

/// How many episodes are downloading right now.
private struct DownloadsBadge: View {
    var body: some View {
        let n = DownloadManager.shared.active.count
        if n > 0 {
            Text(verbatim: "\(n)")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 16, minHeight: 16)
                .background(Color.accentColor, in: Capsule())
                // Seen on the chosen tab's purple too.
                .overlay(Capsule().stroke(Color.white.opacity(0.9), lineWidth: 1.5))
                .offset(x: -10, y: -2)
        }
    }
}

/// Reads the player's state only here, so a frame of the player's move
/// redraws just the bar's position.
private struct TabBarHiding: ViewModifier {
    let player: ObjectIdentifier?

    func body(content: Content) -> some View {
        let now = NowPlaying.shared
        let open = player != nil || now.model != nil
        let player: CGFloat = open ? min(max(now.progress, 0), 1) : 1
        // Picking episodes on a title page: the picking bar takes its place.
        let shown: CGFloat = EpisodeSelection.shared.active ? 0 : player
        content.modifier(TabBarSlide(shown: shown))
    }
}

/// Slides a bottom bar away while the player is open.
struct PlayerOpenHiding: ViewModifier {
    var player: ObjectIdentifier?

    func body(content: Content) -> some View {
        let now = NowPlaying.shared
        let open = player != nil || now.model != nil
        let shown: CGFloat = open ? min(max(now.progress, 0), 1) : 1
        content.modifier(TabBarSlide(shown: shown))
    }
}

struct TabBarSlide: ViewModifier, Animatable {
    var shown: CGFloat

    var animatableData: CGFloat {
        get { shown }
        set { shown = newValue }
    }

    func body(content: Content) -> some View {
        let hidden: CGFloat = 1 - shown
        let drop: CGFloat = hidden * (AppTabBar.height + 60)
        // Only slides: fading glass makes the GPU draw it off screen on
        // every frame of the player's move.
        content
            .offset(y: drop)
            .allowsHitTesting(shown > 0.95)
    }
}

/// Where each tab's navigation stands, so tapping its button again can
/// take it back to the first page.
@MainActor
@Observable
final class TabRouter {
    static let shared = TabRouter()
    private var paths: [AppTab: NavigationPath] = [:]

    func path(_ tab: AppTab) -> Binding<NavigationPath> {
        Binding(get: { self.paths[tab] ?? NavigationPath() },
                set: { self.paths[tab] = $0 })
    }

    func popToRoot(_ tab: AppTab) {
        guard let p = paths[tab], !p.isEmpty else { return }
        paths[tab] = NavigationPath()
    }
}

/// Pages under Settings, opened by value so the stack can be reset.
enum SettingsRoute: Hashable {
    case history, backups, logs, smartPlayback
}
