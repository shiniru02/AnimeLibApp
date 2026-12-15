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
/// with a ring, the title and episode, and the time left (or percent).
struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        Ring(state: s, size: 42, line: 4)
                        Names(state: s)
                        Spacer(minLength: 4)
                        Value(state: s)
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                Ring(state: s, size: 20, line: 2.5)
                    .padding(.leading, 2)
            } compactTrailing: {
                Value(state: s)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .frame(maxWidth: 46)
            } minimal: {
                Ring(state: s, size: 20, line: 2.5)
            }
            .keylineTint(accent)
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

/// Time left, counting down by itself; percent when there is no estimate
/// yet; nothing once it has ended (the ring shows how).
private struct Value: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        Group {
            if state.finished {
                EmptyView()
            } else if let b = state.etaEnd, b > Date() {
                Text(timerInterval: Date()...b, countsDown: true)
            } else {
                Text(verbatim: "\(Int(state.fraction * 100))%")
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .foregroundStyle(accent)
        .lineLimit(1)
    }
}

/// A ring that fills, with an arrow inside; a check or a mark when done.
private struct Ring: View {
    let state: DownloadActivityAttributes.ContentState
    let size: CGFloat
    let line: CGFloat

    var body: some View {
        ZStack {
            if state.finished {
                Circle().fill(state.done > 0 ? accent : Color.orange)
                Image(systemName: state.done > 0 ? "checkmark" : "exclamationmark")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                progress
                Image(systemName: "arrow.down")
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var progress: some View {
        if let a = state.etaStart, let b = state.etaEnd, b > a {
            ProgressView(timerInterval: a...b, countsDown: false, label: { EmptyView() },
                         currentValueLabel: { EmptyView() })
                .progressViewStyle(.circular)
                .tint(accent)
        } else {
            ZStack {
                Circle()
                    .stroke(accent.opacity(0.3), lineWidth: line)
                Circle()
                    .trim(from: 0, to: max(state.fraction, 0.03))
                    .stroke(accent, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .padding(line / 2)
        }
    }
}

/// The same row on the lock screen, with a thin bar under the names.
private struct LockScreenView: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 13) {
            Ring(state: state, size: 40, line: 4)
            VStack(alignment: .leading, spacing: 6) {
                Names(state: state)
                if !state.finished { Bar(state: state) }
            }
            Spacer(minLength: 4)
            Value(state: state)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

private struct Bar: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        Group {
            if let a = state.etaStart, let b = state.etaEnd, b > a {
                ProgressView(timerInterval: a...b, countsDown: false, label: { EmptyView() },
                             currentValueLabel: { EmptyView() })
            } else {
                ProgressView(value: state.fraction)
            }
        }
        .progressViewStyle(.linear)
        .tint(accent)
    }
}
