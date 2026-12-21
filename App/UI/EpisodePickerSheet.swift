import SwiftUI

// MARK: - Episodes

/// List of episodes that opens on the current one.
struct EpisodePickerSheet: View {
    let model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    private var store: Store { Store.shared }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(model.episodes) { ep in
                    Button {
                        dismiss()
                        Task { await model.load(ep, resume: true) }
                    } label: {
                        row(ep)
                    }
                    .id(ep.id)
                    .listRowBackground(ep == model.episode ? Color.accentColor.opacity(0.16) : nil)
                }
                .listStyle(.plain)
                .task {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    proxy.scrollTo(model.episode.id, anchor: .center)
                }
            }
            .navigationTitle("Серии")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ ep: Episode) -> some View {
        let p = store.progress[ep.id]
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ep.title)
                        .font(.body.weight(ep == model.episode ? .semibold : .regular))
                        .foregroundStyle(ep == model.episode ? Color.accentColor : .primary)
                    if Fillers.shared.isFiller(ep, slug: model.anime.slug) { FillerBadge() }
                }
                if let name = ep.shownName(in: model.anime.slug), !name.isEmpty {
                    Text(name)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if DownloadManager.shared.local(ep.id) != nil {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Скачана")
            }
            if ep == model.episode {
                Image(systemName: "play.fill").foregroundStyle(.tint)
            } else if SiteSync.shared.isWatched(ep, slug: model.anime.slug, episodes: model.episodes) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
            } else if let p, p.fraction > 0.02 {
                ProgressView(value: p.fraction)
                    .frame(width: 44)
                    .tint(.accentColor)
            }
        }
        .contentShape(Rectangle())
    }
}
