import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AnimeLibWidgets: WidgetBundle {
    var body: some Widget {
        DownloadLiveActivity()
    }
}

/// The app's accent colour (the extension has no asset catalog of its own).
private let accent = Color(red: 0.6, green: 0.431, blue: 0.918)

/// Download progress in the Dynamic Island and on the lock screen: one row
/// with the title and episode, and the percent inside a ring that fills.
struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            // iOS can show the activity as a grey placeholder (bars instead of
            // words, as on a sideloaded install); nothing here is private,
            // so it is always drawn as is.
            LockScreenView(state: context.state)
                .unredacted()
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        Cover(state: s, width: 36, height: 51, radius: 7)
                        Names(state: s)
                        Spacer(minLength: 4)
                        PercentRing(state: s, size: 46, line: 4, font: 13)
                    }
                    .padding(.horizontal, 8)
                    .unredacted()
                }
            } compactLeading: {
                CompactLeading(state: s).unredacted()
            } compactTrailing: {
                PercentRing(state: s, size: 22, line: 2.5, font: 8).unredacted()
            } minimal: {
                PercentRing(state: s, size: 22, line: 2.5, font: 8).unredacted()
            }
            .keylineTint(accent)
        }
    }
}

/// The cover at the island's left, or an arrow without one.
private struct CompactLeading: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        let s = state
        Group {
            if s.cover != nil || s.coverFile != nil {
                Cover(state: s, width: 18, height: 24, radius: 4)
                    .padding(.leading, 2)
            } else {
                Image(systemName: s.finished ? (s.done > 0 ? "checkmark" : "exclamationmark") : "arrow.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(s.finished && s.done == 0 ? Color.orange : accent)
                    .padding(.leading, 4)
            }
        }
    }
}

/// The title's cover; nothing at all when the app couldn't send one.
private struct Cover: View {
    let state: DownloadActivityAttributes.ContentState
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat

    /// The full cover from the shared folder; the small one sent with the
    /// activity when the folder can't be read.
    private var image: UIImage? {
        let full = state.coverFile.flatMap { SharedCovers.image(named: $0) } ?? state.cover.flatMap { UIImage(data: $0) }
        return full.map { SharedCovers.fitted($0, to: CGSize(width: width, height: height)) }
    }

    var body: some View {
        if let img = image {
            Image(uiImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }
}

/// The title on top, the episode and its place in the batch under it.
private struct Names: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(state.anime)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(state.line)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)
        }
    }
}

/// The percent inside a ring that fills with it; a check or a mark once
/// it has ended.
private struct PercentRing: View {
    let state: DownloadActivityAttributes.ContentState
    let size: CGFloat
    let line: CGFloat
    let font: CGFloat

    var body: some View {
        ZStack {
            if state.finished {
                Circle().fill(state.done > 0 ? accent : Color.orange)
                Image(systemName: state.done > 0 ? "checkmark" : "exclamationmark")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Circle()
                    .stroke(accent.opacity(0.28), lineWidth: line)
                Circle()
                    .trim(from: 0, to: max(state.fraction, 0.02))
                    .stroke(accent, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(verbatim: percent)
                    .font(.system(size: font, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .padding(line)
            }
        }
        .padding(state.finished ? 0 : line / 2)
        .frame(width: size, height: size)
    }

    /// «42%» when there is room for the sign, «42» in the small ring.
    private var percent: String {
        let n = Int((state.fraction * 100).rounded(.down))
        return font >= 11 ? "\(n)%" : "\(n)"
    }
}

/// The same row on the lock screen.
private struct LockScreenView: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 13) {
            Cover(state: state, width: 38, height: 54, radius: 8)
            Names(state: state)
            Spacer(minLength: 4)
            PercentRing(state: state, size: 48, line: 4.5, font: 13)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}
