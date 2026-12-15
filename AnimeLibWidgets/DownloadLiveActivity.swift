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

/// Download progress in the Dynamic Island and on the lock screen.
struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StateIcon(state: s)
                        .font(.title2)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if s.total > 1 {
                        Text(verbatim: "\(s.done)/\(s.total)")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(s.title)
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(s.detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        DownloadBar(state: s)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                StateIcon(state: s)
            } compactTrailing: {
                DownloadRing(state: s)
                    .frame(width: 18, height: 18)
            } minimal: {
                DownloadRing(state: s)
                    .frame(width: 18, height: 18)
            }
            .keylineTint(accent)
        }
    }
}

private struct StateIcon: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        Image(systemName: state.finished
              ? (state.done > 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
              : "arrow.down.circle.fill")
            .foregroundStyle(state.finished && state.done == 0 ? Color.orange : accent)
    }
}

/// The bar fills by itself towards the expected end while the app sleeps.
private struct DownloadBar: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        Group {
            if state.finished {
                ProgressView(value: 1.0)
            } else if let a = state.etaStart, let b = state.etaEnd, b > a {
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

private struct DownloadRing: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        if state.finished {
            Image(systemName: state.done > 0 ? "checkmark" : "exclamationmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(state.done > 0 ? accent : Color.orange)
        } else if let a = state.etaStart, let b = state.etaEnd, b > a {
            ProgressView(timerInterval: a...b, countsDown: false, label: { EmptyView() },
                         currentValueLabel: { EmptyView() })
                .progressViewStyle(.circular)
                .tint(accent)
        } else {
            ProgressView(value: state.fraction)
                .progressViewStyle(.circular)
                .tint(accent)
        }
    }
}

private struct LockScreenView: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                StateIcon(state: state)
                    .font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(state.detail)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if state.total > 1 {
                    Text(verbatim: "\(state.done)/\(state.total)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            DownloadBar(state: state)
        }
        .padding(16)
    }
}
