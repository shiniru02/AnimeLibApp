import SwiftUI

// MARK: - Pieces

/// A rounded "dropdown" button under the video.
struct PickerChip: View {
    let icon: String
    let title: String
    var showsChevron = true

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
            Text(title)
                .font(.chip)
                .lineLimit(1)
                .truncationMode(.tail)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .frame(minHeight: 38)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .contentShape(Capsule())
    }
}

extension View {
    /// Glass laid under the content, not around it: a system button inside
    /// (AirPlay) stays a plain view, so its menu opens from where it is.
    func glassBehind<S: Shape>(_ shape: S) -> some View {
        background { Color.clear.glass(shape) }
    }

    /// Liquid Glass on iOS 26, a blurred material before that.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }
}

/// Round glass button, like the ones in picture in picture.
struct GlassCircleButton: View {
    let systemImage: String
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .contentShape(Circle())
                .glass(Circle())
        }
        .buttonStyle(.plain)
    }
}
