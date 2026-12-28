import SwiftUI

/// A part of the episode being set by hand, while the video plays.
struct SkipFixDraft: Equatable {
    var kind: SkipSegment.Kind
    var from: Double
    var to: Double
    /// Opened from a mark already there: it can be taken away.
    var editing: Bool

    static let kinds: [SkipSegment.Kind] = [.opening, .recap, .ending]
    var isValid: Bool { to > from + 5 }
}

extension PlayerModel {
    /// «Исправить» beside a mark, or «Добавить метку» with none.
    func startFix(_ mark: SkipSegment?) {
        if let mark {
            fixDraft = SkipFixDraft(kind: SkipFixDraft.kinds.contains(mark.kind) ? mark.kind : .opening,
                                    from: mark.from, to: mark.to, editing: true)
        } else {
            let now = currentTime
            let missing = SkipFixDraft.kinds.first { k in !skips.contains { $0.kind == k } } ?? .opening
            fixDraft = SkipFixDraft(kind: missing, from: now, to: min(now + 90, max(duration, now + 90)), editing: false)
        }
    }

    /// Kept for this episode and dub, over what was found; nil: no such part.
    func saveFix(_ d: SkipFixDraft, removed: Bool = false) {
        guard let t = current else { return }
        let info = Bundle.main.infoDictionary
        SkipFixes.shared.set(.init(
            date: Date(),
            build: "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))",
            title: anime.title, slug: anime.slug, episode: episode.number, episodeId: episode.id,
            dub: t.team, team: SkipDetector.teamKey(t), kind: d.kind,
            from: removed ? nil : d.from, to: removed ? nil : d.to,
            found: foundSkips.filter { $0.kind == d.kind || min($0.to, d.to) - max($0.from, d.from) > 5 },
            log: SkipReports.skipLines(Log.shared.lines)))
        fixDraft = nil
        guard !removed else { return }
        // The other episodes learn the part's sound.
        let mark = SkipSegment(kind: d.kind, from: d.from, to: d.to, source: SkipFixes.source)
        let slug = anime.slug, list = episodes, ep = episode
        Task {
            guard await SkipDetector.shared.learn(fix: mark, slug: slug, episodes: list, episode: ep, translation: t) else { return }
            for e in list where e.id != ep.id {
                DownloadManager.shared.forgetSkips(e.id)
                SmartCache.shared.forgetSkips(e.id)
            }
        }
    }
}

/// Under the video, where its text is (on a wide iPad in the column, in
/// landscape over the bottom of the video): set the part by watching.
struct SkipFixPanel: View {
    let model: PlayerModel
    /// Over the video in landscape: smaller, see-through.
    var compact = false

    var body: some View {
        if let d = model.fixDraft {
            content(d)
        }
    }

    private func content(_ d: SkipFixDraft) -> some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            HStack {
                Text(d.editing ? "Исправить метку" : "Добавить метку")
                    .font(.sectionTitle)
                Spacer()
                Button { model.fixDraft = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Закрыть")
                .accessibilityIdentifier("fix.close")
            }
            Picker("Часть", selection: binding(\.kind, d)) {
                ForEach(SkipFixDraft.kinds, id: \.self) { Text(SkipInfo.name($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("fix.kind")
            edge("Начало", \.from, id: "fix.from")
            edge("Конец", \.to, id: "fix.to")
            if !compact {
                Text("Включите видео и нажмите «Сейчас» в начале и в конце. Нажатие на время — перейти туда.")
                    .font(.meta)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if d.editing {
                    Button("Удалить метку", role: .destructive) { model.saveFix(d, removed: true) }
                        .buttonStyle(PrimaryButtonStyle(fill: Color(uiColor: .tertiarySystemFill), text: .red))
                        .accessibilityIdentifier("fix.remove")
                }
                Button("Сохранить") { model.saveFix(d) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!d.isValid)
                    .accessibilityIdentifier("fix.save")
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground).opacity(compact ? 0.92 : 1),
                    in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fix.panel")
    }

    /// The panel still draws for a moment as it goes away, with no draft.
    private func binding<V>(_ path: WritableKeyPath<SkipFixDraft, V>, _ last: SkipFixDraft) -> Binding<V> {
        Binding(get: { model.fixDraft?[keyPath: path] ?? last[keyPath: path] },
                set: { model.fixDraft?[keyPath: path] = $0 })
    }

    private func edge(_ name: String, _ path: WritableKeyPath<SkipFixDraft, Double>, id: String) -> some View {
        let value = model.fixDraft?[keyPath: path] ?? 0
        return HStack(spacing: 8) {
            Button { model.seek(value) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.meta).foregroundStyle(.secondary)
                    Text(Timecode.display(value))
                        .font(.title3.bold())
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                }
                .frame(minWidth: 70, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id + ".time")
            Spacer(minLength: 4)
            Button("−1 с") { model.fixDraft?[keyPath: path] = max(0, value - 1) }
                .buttonStyle(CapsuleButtonStyle())
            Button("Сейчас") { model.fixDraft?[keyPath: path] = model.currentTime }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
                .accessibilityIdentifier(id + ".now")
            Button("+1 с") { model.fixDraft?[keyPath: path] = value + 1 }
                .buttonStyle(CapsuleButtonStyle())
        }
    }
}
