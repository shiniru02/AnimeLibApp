import SwiftUI

// One set of sizes, weights and corners for the whole app, so the same
// kind of thing looks the same on every screen.

enum Radius {
    /// Badges, tags, tiny previews.
    static let small: CGFloat = 6
    /// Covers.
    static let cover: CGFloat = 8
    /// Cards: the banner, episode frames, panels.
    static let card: CGFloat = 12
}

extension Font {
    /// «Продолжить просмотр», «Серии».
    static let sectionTitle = Font.title3.bold()
    /// A title under a cover or an episode frame.
    static let cardTitle = Font.subheadline.weight(.semibold)
    /// The grey line under it: «12 эп. · пт», «Осталось 19 мин».
    static let meta = Font.footnote
    /// Chips and small buttons.
    static let chip = Font.subheadline.weight(.semibold)
    /// «СКОРО», «СЕЙЧАС», «★ 9.7».
    static let badge = Font.caption2.weight(.bold)
}

extension Color {
    /// «НОВАЯ» and other good news.
    static let fresh = Color(red: 0.20, green: 0.70, blue: 0.42)
}

/// A small tag on a cover or a frame.
struct Badge: View {
    let text: String
    var color: Color = .accentColor

    var body: some View {
        Text(text)
            .font(.badge)
            .monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(color, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
    }
}

/// A section's title, with «Все ›» when there is more to open.
struct SectionHeader<Trailing: View>: View {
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
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.sectionTitle)
                .lineLimit(1)
            Spacer(minLength: 0)
            trailing
        }
    }
}

/// «Все ›» at the end of a section header.
struct AllLink: View {
    var label = "Все"

    var body: some View {
        HStack(spacing: 3) {
            Text(label)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.accentColor)
    }
}

/// A chip or a small button: a capsule of one height everywhere.
struct CapsuleButtonStyle: ButtonStyle {
    /// Filled with the accent: the chosen filter, the main action.
    var prominent = false
    /// Accent-coloured text on the usual grey: an action beside chips.
    var tinted = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.chip)
            .lineLimit(1)
            .foregroundStyle(prominent ? Color.white : (tinted ? Color.accentColor : Color.primary))
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .background(prominent ? Color.accentColor : Color(uiColor: .tertiarySystemFill), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.snappy(duration: 0.2), value: prominent)
    }
}

/// Russian sizes: «212,9 МБ», not «212.9 MB».
enum ByteText {
    static func string(_ bytes: Int64) -> String {
        let units = ["Б", "КБ", "МБ", "ГБ", "ТБ"]
        var v = Double(max(bytes, 0))
        var i = 0
        while v >= 1000 && i < units.count - 1 { v /= 1000; i += 1 }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = i >= 2 ? 1 : 0
        return "\(f.string(from: NSNumber(value: v)) ?? "\(v)") \(units[i])"
    }
}

extension Locale {
    /// Dates and times read in Russian whatever the phone's language.
    static let ru = Locale(identifier: "ru_RU")
}

/// Room under a screen's scrolling content for the floating tab bar, and
/// for the small player window when it rests at the bottom, so every list
/// scrolls to its very end. Put it on each scroll view, list or form that
/// sits under the tab bar (a pushed page too: the room set around the tab
/// doesn't reach into its NavigationStack).
struct TabBarRoom: ViewModifier {
    @MainActor static var height: CGFloat {
        let now = NowPlaying.shared
        let safe = now.safeBottom
        var h = AppTabBar.height + AppTabBar.bottomGap(safe) - safe + 12
        if now.model != nil, !now.expanded, !now.padFullScreen,
           now.corner == .bottomLeading || now.corner == .bottomTrailing {
            h += now.miniSize.height + 10
        }
        return h
    }

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: Self.height).allowsHitTesting(false)
        }
    }
}

extension View {
    /// See ``TabBarRoom``.
    func tabBarRoom() -> some View { modifier(TabBarRoom()) }
}

extension View {
    /// Every sheet from the bottom is opaque at any height (the system makes
    /// a low one glass): one look for all of them.
    func solidSheet() -> some View {
        presentationBackground(Color(uiColor: .systemBackground))
    }
}
