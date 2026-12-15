import SwiftUI

enum AppTab: Hashable {
    case library, downloads, history, settings, catalog
}

/// The app's own tab bar: taller than the system one, with a label under
/// each icon, and the catalog with search in a round button on its own.
/// Being the app's own view, it lies over the mini player (the system tab
/// bar can't do that without breaking the app), and it slides away while
/// the player is open, following the swipe.
struct AppTabBar: View {
    static let height: CGFloat = 64
    /// Space under the bar, measured from the screen's edge.
    static func bottomGap(_ safeBottom: CGFloat) -> CGFloat { max(safeBottom - 12, 10) }

    let selection: AppTab
    let select: (AppTab) -> Void
    @Namespace private var ns

    private struct Item: Identifiable {
        let tab: AppTab
        let title: String
        let icon: String
        var id: AppTab { tab }
    }

    private static let tabs: [Item] = [
        Item(tab: .library, title: "Библиотека", icon: "books.vertical.fill"),
        Item(tab: .downloads, title: "Скачанное", icon: "arrow.down.circle.fill"),
        Item(tab: .history, title: "История", icon: "clock.fill"),
        Item(tab: .settings, title: "Настройки", icon: "gearshape.fill"),
    ]

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(Self.tabs) { t in
                    item(t.tab, title: t.title, icon: t.icon)
                }
            }
            .padding(.horizontal, 5)
            .frame(height: Self.height)
            .glass(Capsule())

            Button { select(.catalog) } label: {
                label(title: "Каталог", icon: "magnifyingglass", on: selection == .catalog)
                    .frame(width: Self.height, height: Self.height)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glass(Circle())
            .accessibilityLabel("Каталог и поиск")
        }
        .padding(.horizontal, 14)
        .modifier(TabBarHiding())
        .sensoryFeedback(.selection, trigger: selection)
    }

    private func item(_ tab: AppTab, title: String, icon: String) -> some View {
        let on = selection == tab
        return Button { select(tab) } label: {
            label(title: title, icon: icon, on: on)
                .overlay(alignment: .topTrailing) {
                    if tab == .downloads { DownloadsBadge() }
                }
                .frame(maxWidth: .infinity)
                .frame(height: Self.height - 10)
                .background {
                    if on {
                        Capsule()
                            .fill(Color.primary.opacity(0.09))
                            .matchedGeometryEffect(id: "selected", in: ns)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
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
                .offset(x: -10, y: -2)
        }
    }
}

/// Reads the player's state only here, so a frame of the player's move
/// redraws just the bar's position.
private struct TabBarHiding: ViewModifier {
    func body(content: Content) -> some View {
        let now = NowPlaying.shared
        let shown: CGFloat = now.model == nil ? 1 : min(max(now.progress, 0), 1)
        content.modifier(TabBarSlide(shown: shown))
    }
}

private struct TabBarSlide: ViewModifier, Animatable {
    var shown: CGFloat

    var animatableData: CGFloat {
        get { shown }
        set { shown = newValue }
    }

    func body(content: Content) -> some View {
        let hidden: CGFloat = 1 - shown
        let drop: CGFloat = hidden * (AppTabBar.height + 60)
        let fade: CGFloat = min(shown * 1.4, 1)
        content
            .offset(y: drop)
            .opacity(fade)
            .allowsHitTesting(shown > 0.95)
    }
}
