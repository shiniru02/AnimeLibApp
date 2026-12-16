import SwiftUI

// Covers are 2:3 with rounded corners and a thin border; the title and a
// grey line go under the cover, never over the picture.

struct CoverView: View {
    let url: URL?
    var cornerRadius: CGFloat = Radius.cover

    var body: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay { RemoteImage(url: url) }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(uiColor: .quaternarySystemFill), lineWidth: 1)
            )
    }
}

/// A title in a row or a grid: the cover, its badges, the title under it
/// and, if there is one, a grey line («12 эп. · пт»).
struct AnimeGridCell: View {
    let anime: Anime
    /// The rating, on the cover's top right.
    var badge: String?
    /// «НОВАЯ», «СКОРО», on the top left.
    var flag: String?
    var flagColor: Color = .accentColor
    var caption: String?
    /// The zoom into the title page starts from the cover.
    var namespace: Namespace.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover
            VStack(alignment: .leading, spacing: 2) {
                Text(anime.title)
                    .font(.cardTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                if let caption, !caption.isEmpty {
                    Text(caption)
                        .font(.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
    }

    private var cover: some View {
        // The thumbnail is 230 px wide: blurry on a 3x screen, so the full cover first.
        CoverView(url: anime.cover ?? anime.thumb)
            .overlay(alignment: .topLeading) {
                if let flag { Badge(text: flag, color: flagColor).padding(6) }
            }
            .overlay(alignment: .topTrailing) {
                if let badge { Badge(text: badge, color: .black.opacity(0.65)).padding(6) }
            }
            .zoomSource(anime.slug, in: namespace)
    }
}

/// The page's main action («Продолжить · Серия 760 с 4:24»): a wide
/// capsule; how much of the episode is seen shows as a lighter part.
struct PrimaryButtonStyle: ButtonStyle {
    var progress: Double?
    var fill: Color = .accentColor
    var text: Color = .white
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(text)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        fill
                        if let progress, progress > 0.01 {
                            Color.white.opacity(0.16)
                                .frame(width: g.size.width * min(progress, 1))
                        }
                    }
                }
            }
            .clipShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : (enabled ? 1 : 0.5))
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Covers and cards dim while pressed.
struct DarkOverlayButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Description that expands on tap, like Aidoku's.
struct ExpandableText: View {
    let text: String
    @Binding var expanded: Bool
    @State private var width: CGFloat = 0

    private static let lines = 2
    private static let more = "Ещё"

    var body: some View {
        Button {
            withAnimation(.snappy) { expanded.toggle() }
        } label: {
            label
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    GeometryReader { g in
                        Color.clear
                            .onAppear { width = g.size.width }
                            .onChange(of: g.size.width) { _, w in width = w }
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Folded: as much as fits in two lines with «… Ещё» closing the second
    /// one; a text that fits whole has no «Ещё».
    @ViewBuilder private var label: some View {
        if expanded || width <= 0 {
            Text(text).lineLimit(expanded ? nil : Self.lines)
        } else if let cut = Self.cut(Self.flat(text), width: width) {
            (Text(cut + "… ") + Text(Self.more).foregroundColor(.accentColor).fontWeight(.semibold))
                .lineLimit(Self.lines)
        } else {
            Text(Self.flat(text)).lineLimit(Self.lines)
        }
    }

    /// Folded, paragraphs run on: two lines of text, not one and a gap.
    static func flat(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func height(_ s: String, _ width: CGFloat, _ font: UIFont) -> CGFloat {
        (s as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading],
                                     attributes: [.font: font], context: nil).height
    }

    /// The longest start of the text that leaves room for «… Ещё»; nil when
    /// the whole text fits.
    static func cut(_ text: String, width: CGFloat) -> String? {
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        // Two lines as the text system lays them out, leading included.
        let limit = height(Array(repeating: "Ая", count: lines).joined(separator: "\n"), width, font) + 1
        guard height(text, width, font) > limit else { return nil }
        let chars = Array(text)
        var lo = 0, hi = chars.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            let candidate = String(chars[0..<mid]) + "… " + more
            if height(candidate, width, font) <= limit { lo = mid } else { hi = mid - 1 }
        }
        // End on a whole word, without trailing spaces or commas.
        var cut = String(chars[0..<lo])
        if let space = cut.lastIndex(of: " "), cut.distance(from: space, to: cut.endIndex) < 14 {
            cut = String(cut[..<space])
        }
        return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:—-\n"))
    }
}

struct ErrorView: View {
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label("Не загрузилось", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            if let retry {
                Button("Повторить", action: retry)
                    .buttonStyle(.bordered)
            }
        }
    }
}

struct LoginPrompt: View {
    var text = "Войдите в аккаунт AnimeLib, чтобы видеть свои списки и смотреть в плеере AnimeLib."
    @State private var showLogin = false

    var body: some View {
        ContentUnavailableView {
            Label("Нужен вход", systemImage: "person.crop.circle")
        } description: {
            Text(text)
        } actions: {
            Button("Войти") { showLogin = true }
                .buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $showLogin) { LoginView() }
    }
}

// MARK: - Zoom transition (iOS 18+), as in Aidoku

extension View {
    @ViewBuilder
    func zoomSource(_ id: String, in ns: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let ns {
            self.matchedTransitionSource(id: id, in: ns)
        } else {
            self
        }
    }

    @ViewBuilder
    func zoomDestination(_ id: String, in ns: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let ns {
            self.navigationTransition(.zoom(sourceID: id, in: ns))
        } else {
            self
        }
    }
}

/// Destinations shared by every tab.
struct CatalogRoute: Hashable {
    let sort: API.Sort
}

extension View {
    func animeDestinations(_ ns: Namespace.ID) -> some View {
        self
            .navigationDestination(for: Anime.self) { anime in
                AnimeDetailView(anime: anime, namespace: ns)
                    .navigationBarShown()
                    .zoomDestination(anime.slug, in: ns)
            }
            .navigationDestination(for: CatalogRoute.self) { route in
                AnimeGridScreen(title: route.sort.title, namespace: ns) { page in
                    try await API.shared.catalog(page: page, query: nil, sort: route.sort)
                }
                .navigationBarShown()
            }
    }
}

/// Cell that opens the title.
struct AnimeLink: View {
    let anime: Anime
    let namespace: Namespace.ID
    var badge: String?
    var flag: String?
    var flagColor: Color = .accentColor
    var caption: String?

    var body: some View {
        NavigationLink(value: anime) {
            AnimeGridCell(anime: anime, badge: badge, flag: flag, flagColor: flagColor,
                          caption: caption, namespace: namespace)
        }
        .buttonStyle(DarkOverlayButtonStyle())
    }
}

/// Top section title styled to match the Feed ("Лента") header across all tabs.
struct FeedPageHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    init(_ title: String) where Trailing == EmptyView {
        self.title = title
        self.trailing = EmptyView()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.largeTitle.bold())
                .lineLimit(1)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }
}

/// Soft top fade so scrolled rows blend smoothly beneath a section header.
struct TopFadeBar: View {
    var color = Color(uiColor: .systemBackground)
    var height: CGFloat = 10

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: color, location: 0),
                .init(color: color, location: 0.45),
                .init(color: color.opacity(0), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
    }
}

/// A swipe back in progress, or let go of a moment ago. The finger lifts
/// over whatever row it started on, and that row's button would fire:
/// an episode opened by a swipe back that was let go of.
@MainActor
enum BackSwipe {
    static var busyUntil = Date.distantPast
    static var busy: Bool { Date() < busyUntil }
}

/// The navigation bar on a pushed screen. The tabs' root screens hide it,
/// and SwiftUI loses the pushed screen's bar when a swipe back is started
/// and then let go of: the back button and the menu vanished. UIKit is
/// told to show it again whenever the screen ends up in front.
private struct NavBarKeeper: UIViewControllerRepresentable {
    /// Called when the screen is in front again after a swipe back that was
    /// let go of: SwiftUI's own bar is put up again from scratch.
    var onReturn: () -> Void = {}

    func makeUIViewController(context: Context) -> Keeper { Keeper() }
    func updateUIViewController(_ vc: Keeper, context: Context) { vc.onReturn = onReturn }

    final class Keeper: UIViewController {
        var onReturn: () -> Void = {}
        /// A leave started and hasn't finished: on coming back it was let go of.
        private var leaving = false

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            leaving = true
            BackSwipe.busyUntil = .distantFuture
            guard let coordinator = transitionCoordinator else {
                BackSwipe.busyUntil = Date().addingTimeInterval(0.35)
                return
            }
            coordinator.animate(alongsideTransition: nil) { [weak self] ctx in
                BackSwipe.busyUntil = Date().addingTimeInterval(0.35)
                if ctx.isCancelled { self?.repair("отмена жеста") }
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            leaving = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            BackSwipe.busyUntil = Date().addingTimeInterval(0.2)
            if leaving {
                leaving = false
                repair("вернулись на экран")
            } else if let nav = navigationController, nav.isNavigationBarHidden {
                nav.setNavigationBarHidden(false, animated: false)
            }
        }

        /// The bar after a let-go swipe back (the zoom one too): hidden, or
        /// shown with its buttons faded out. It is put up again.
        private func repair(_ why: String) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let nav = self.navigationController else { return }
                log("Кнопки сверху: восстанавливаю (\(why))")
                nav.setNavigationBarHidden(true, animated: false)
                nav.setNavigationBarHidden(false, animated: false)
                nav.navigationBar.alpha = 1
                Self.unfade(nav.navigationBar)
                nav.navigationBar.setNeedsLayout()
                nav.navigationBar.layoutIfNeeded()
                self.onReturn()
            }
        }

        /// Buttons left see-through by the cancelled move are shown again.
        private static func unfade(_ v: UIView) {
            for sub in v.subviews {
                if sub is UIControl || String(describing: type(of: sub)).contains("Button") {
                    if sub.alpha < 0.05 { sub.alpha = 1 }
                }
                unfade(sub)
            }
        }
    }
}

/// Shows the bar, and puts SwiftUI's bar up again after a let-go swipe back.
private struct NavBarShown: ViewModifier {
    @State private var rebuild = false

    func body(content: Content) -> some View {
        content
            .toolbar(rebuild ? .hidden : .visible, for: .navigationBar)
            .background(NavBarKeeper(onReturn: {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { rebuild = true }
                DispatchQueue.main.async { withTransaction(t) { rebuild = false } }
            }).frame(width: 0, height: 0))
    }
}

extension View {
    /// The navigation bar shown, and kept after a swipe back that was let go of.
    func navigationBarShown() -> some View {
        modifier(NavBarShown())
    }
}
