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
    /// Between the chosen tab's pill and its label, on each side.
    static let roomiest: CGFloat = 16
    /// Space under the bar, measured from the screen's edge.
    static func bottomGap(_ safeBottom: CGFloat) -> CGFloat { max(safeBottom - 12, 10) }

    let selection: AppTab
    let select: (AppTab) -> Void
    /// The open player, from the root view.
    let player: ObjectIdentifier?
    @Namespace private var ns
    @FocusState private var fieldFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var width: CGFloat = PlayerWindow.keyWindow()?.bounds.width ?? 390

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

    /// The labels' own widths: what is left of the screen goes around them.
    private static let labels: CGFloat = {
        let font = UIFont.systemFont(ofSize: 10, weight: .semibold)
        return tabs.reduce(0) { $0 + ceil(($1.title as NSString).size(withAttributes: [.font: font]).width) }
    }()

    /// The space beside each label: as much as fits, up to `roomiest`.
    static func room(_ width: CGFloat) -> CGFloat {
        let sides: CGFloat = 28, between: CGFloat = 10, inner: CGFloat = 10
        return min(max((width - sides - between - inner - height - labels) / CGFloat(tabs.count * 2), 6), roomiest)
    }

    var body: some View {
        let searching: Bool = SearchState.shared.active
        HStack(spacing: 10) {
            if !searching {
                tabs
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
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.spring(duration: 0.42, bounce: 0), value: searching)
        .modifier(TabBarHiding(player: player))
        // The system's bar has a feel of its own.
        .sensoryFeedback(trigger: selection) { _, _ in if #available(iOS 26.0, *) { nil } else { .selection } }
    }

    /// The system's own tab bar on iOS 26: its look, its press and the lens
    /// that follows the finger from tab to tab.
    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 26.0, *) {
            SystemTabs(items: Self.tabs.map { ($0.tab, $0.title, $0.icon) }, selection: selection,
                       badge: DownloadManager.shared.active.count, select: select)
                // As wide as there is room for, never wider than the screen: a
                // width kept from full screen pushed the whole app apart.
                .frame(maxWidth: Self.labels + CGFloat(Self.tabs.count * 2) * Self.roomiest + 10)
                .frame(height: Self.height)
        } else {
            HStack(spacing: 0) {
                ForEach(Self.tabs) { t in
                    item(t.tab, title: t.title, icon: t.icon)
                }
            }
            .padding(.horizontal, 5)
            .frame(height: Self.height)
            .glass(Capsule())
        }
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

    /// Brings the keyboard up every time search opens: when the field comes
    /// in, or on a new request while it is still there after a quick close.
    private func callKeyboard() {
        fieldFocused = true
    }

    private func item(_ tab: AppTab, title: String, icon: String) -> some View {
        let on = selection == tab
        return Button { select(tab) } label: {
            label(title: title, icon: icon, on: on)
                .overlay(alignment: .topTrailing) {
                    if tab == .downloads { DownloadsBadge() }
                }
                // As wide as its label and the room around it, so the label
                // stays clear of the pill's rounded ends.
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, Self.room(width))
                .frame(height: Self.height - 10)
                .background {
                    if on {
                        // A shade darker than the bar, with the label in the
                        // accent, as the system's own tab bar does it.
                        Capsule()
                            .fill(Color.black.opacity(scheme == .dark ? 0.65 : 0.1))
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
        .foregroundStyle(on ? Color.accentColor : Color.primary)
    }
}

/// UITabBar by itself, without a tab controller: it lies over the mini
/// player like any other view and hides with the player.
@available(iOS 26.0, *)
private struct SystemTabs: UIViewRepresentable {
    let items: [(tab: AppTab, title: String, icon: String)]
    let selection: AppTab
    let badge: Int
    let select: (AppTab) -> Void

    @MainActor
    final class Coordinator: NSObject, UITabBarDelegate {
        var tabs: [AppTab] = []
        var select: (AppTab) -> Void = { _ in }

        func tabBar(_ bar: UITabBar, didSelect item: UITabBarItem) {
            select(tabs[item.tag])
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TabBarBox {
        let box = TabBarBox()
        box.bar.items = items.enumerated().map { n, i in
            let item = UITabBarItem(title: i.title, image: UIImage(systemName: i.icon), tag: n)
            item.accessibilityIdentifier = "tab.\(i.tab.rawValue)"
            item.badgeColor = UIColor(Color.accentColor)
            return item
        }
        box.bar.tintColor = UIColor(Color.accentColor)
        box.bar.delegate = context.coordinator
        return box
    }

    func updateUIView(_ box: TabBarBox, context: Context) {
        let c = context.coordinator
        c.tabs = items.map(\.tab)
        c.select = select
        let now = box.bar.items?.first { c.tabs[$0.tag] == selection }
        if box.bar.selectedItem !== now { box.bar.selectedItem = now }
        for item in box.bar.items ?? [] {
            let text = c.tabs[item.tag] == .downloads && badge > 0 ? "\(badge)" : nil
            if item.badgeValue != text { item.badgeValue = text }
        }
    }
}

/// The system draws its capsule inside the bar's view, with room around it
/// that differs between an iPhone and an iPad: the bar is laid out larger
/// and moved, so that the capsule lies right in this view.
@available(iOS 26.0, *)
private final class TabBarBox: UIView {
    let bar = UITabBar()
    /// The room beside the capsule and how far below the bar's top its middle is.
    private var sides: CGFloat = 21
    private var middle: CGFloat = 33

    override init(frame: CGRect) {
        super.init(frame: frame)
        // An icon over its label on an iPad too.
        bar.traitOverrides.horizontalSizeClass = .compact
        addSubview(bar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
        bar.layoutIfNeeded()
        // The capsule is the bar's widest part. On an iPad it sank below the
        // search button (2.57.14): its place is read, not assumed.
        guard let capsule = bar.subviews.map(\.frame).filter({ $0.height > 40 && $0.width < bar.bounds.width })
            .max(by: { $0.width < $1.width }), capsule.minX != sides || capsule.midY != middle else { return }
        sides = capsule.minX
        middle = capsule.midY
        place()
    }

    private func place() {
        bar.frame = CGRect(x: -sides, y: bounds.midY - middle, width: bounds.width + sides * 2, height: bounds.height + 21)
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
    /// The tab on screen.
    @ObservationIgnored var tab = Prefs.startTab {
        didSet { if tab != oldValue { NowPlaying.shared.movedAway() } }
    }
    /// Title pages among each tab's open pages: how deep, and whose.
    @ObservationIgnored private var titles: [AppTab: [Int: String]] = [:]

    func path(_ tab: AppTab) -> Binding<NavigationPath> {
        Binding(get: { self.paths[tab] ?? NavigationPath() },
                set: { self.set($0, tab) })
    }

    private func set(_ path: NavigationPath, _ tab: AppTab) {
        let before = paths[tab]?.count ?? 0
        // Pages closed, or a new one in place of a closed one.
        if path.count != before {
            NowPlaying.shared.movedAway()
            titles[tab] = titles[tab]?.filter { $0.key <= min(path.count, before) }
        }
        paths[tab] = path
    }

    /// Opens a title's page in the tab on screen, unless it is there already.
    func open(_ anime: Anime, animated: Bool = true) {
        var path = paths[tab] ?? NavigationPath()
        guard titles[tab]?[path.count] != anime.slug else { return }
        path.append(anime)
        var t = Transaction()
        t.disablesAnimations = !animated
        withTransaction(t) { set(path, tab) }
        titles[tab, default: [:]][path.count] = anime.slug
    }

    /// A title page has come on screen for the first time.
    func opened(_ slug: String) {
        guard let depth = paths[tab]?.count, depth > 0 else { return }
        titles[tab, default: [:]][depth] = slug
    }

    func popToRoot(_ tab: AppTab) {
        guard let p = paths[tab], !p.isEmpty else { return }
        set(NavigationPath(), tab)
    }
}

/// Tells the router whose title page it is, once: a swipe back let go early
/// also shows the page under it.
struct TitleOpened: ViewModifier {
    let slug: String
    @State private var told = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard !told else { return }
            told = true
            TabRouter.shared.opened(slug)
        }
    }
}

/// Pages under Settings, opened by value so the stack can be reset.
enum SettingsRoute: Hashable {
    case history, backups, versions, logs, smartPlayback, animelib, kiku, covers, network, skipReports
}
