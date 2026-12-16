import SwiftUI

// Look and feel follows Aidoku: 2:3 covers with rounded corners and a thin border,
// titles over a bottom gradient, small grey labels and capsule tags.

struct CoverView: View {
    let url: URL?
    var cornerRadius: CGFloat = 5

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

/// Grid cell: cover with the title on a gradient, like Aidoku's library.
struct AnimeGridCell: View {
    let anime: Anime
    var badge: String?

    var body: some View {
        // The thumbnail is 230 px wide: blurry on a 3x screen, so the full cover first.
        CoverView(url: anime.cover ?? anime.thumb)
            .overlay(alignment: .bottomLeading) {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        stops: [.init(color: .clear, location: 0.55), .init(color: .black.opacity(0.75), location: 1)],
                        startPoint: .top, endPoint: .bottom
                    )
                    Text(anime.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .padding(6)
                }
            }
    }
}

struct LabelView: View {
    let text: String
    var background = Color(uiColor: .tertiarySystemFill)

    var body: some View {
        Text(text)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .font(.caption2)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct TagView: View {
    let text: String

    var body: some View {
        Text(text)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .font(.footnote)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color(uiColor: .tertiarySystemFill))
            .clipShape(Capsule())
    }
}

/// Square-ish action button from the title header.
struct ActionButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? Color.white : Color.accentColor)
            .opacity(configuration.isPressed ? 0.4 : 1)
            .font(.system(size: 15, weight: .regular))
            .frame(minWidth: 40, minHeight: 32)
            .padding(.horizontal, selected ? 0 : 0)
            .background(selected ? Color.accentColor : Color(uiColor: .secondarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// Big tinted button ("Смотреть").
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .frame(maxWidth: .infinity)
            .padding(11)
            .foregroundStyle(.white)
            .background(Color.accentColor)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Covers darken while pressed.
struct DarkOverlayButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.black)
                        .opacity(colorScheme == .dark ? 0.5 : 0.3)
                }
            }
    }
}

/// Chip used for folders, qualities and episodes.
struct ChipButtonStyle: ButtonStyle {
    var selected: Bool
    var dimmed = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.white : (dimmed ? Color.secondary : Color.primary))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(selected ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
            .clipShape(Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.snappy(duration: 0.2), value: selected)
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
            (Text(cut + "… ") + Text(Self.more).foregroundColor(.accentColor).fontWeight(.medium))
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
                    .toolbar(.visible, for: .navigationBar)
                    .zoomDestination(anime.slug, in: ns)
            }
            .navigationDestination(for: CatalogRoute.self) { route in
                AnimeGridScreen(title: route.sort.title, namespace: ns) { page in
                    try await API.shared.catalog(page: page, query: nil, sort: route.sort)
                }
                .toolbar(.visible, for: .navigationBar)
            }
    }
}

/// Cell that opens the title.
struct AnimeLink: View {
    let anime: Anime
    let namespace: Namespace.ID
    var badge: String?

    var body: some View {
        NavigationLink(value: anime) {
            AnimeGridCell(anime: anime, badge: badge)
                .zoomSource(anime.slug, in: namespace)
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
