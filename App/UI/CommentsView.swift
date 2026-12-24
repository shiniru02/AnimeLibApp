import SwiftUI

/// Loads comments page by page for one target.
@MainActor
@Observable
final class CommentsModel {
    let target: API.CommentTarget
    private(set) var items: [Comment] = []
    private(set) var loading = false
    private(set) var error: String?
    private(set) var hasNext = true
    private var page = 0

    init(target: API.CommentTarget) { self.target = target }

    func loadMore() async {
        guard !loading, hasNext else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let r = try await API.shared.comments(target, page: page + 1)
            page += 1
            let known = Set(items.map(\.id))
            items += r.items.filter { !known.contains($0.id) }
            hasNext = r.hasNext && !r.items.isEmpty
            log("Комментарии (\(target.postType) \(target.postId)), стр. \(page): \(r.items.count)")
        } catch {
            self.error = Self.text(error)
            log("Комментарии не загрузились: \(error.localizedDescription)")
        }
    }

    static func text(_ error: Error) -> String {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .dataNotAllowed: return "Нет интернета"
        default: return error.localizedDescription
        }
    }

    func reload() async {
        items = []
        page = 0
        hasNext = true
        await loadMore()
    }
}

/// The card under the video, like YouTube's: title, then the first comment.
struct CommentsPreview: View {
    let episode: Episode
    /// Half a row, beside the seasons: no avatar, the text a line longer.
    var compact = false
    let open: () -> Void
    @State private var model: CommentsModel?

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: compact ? 6 : 10) {
                HStack(spacing: 6) {
                    Text("Комментарии")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let m = model, !m.items.isEmpty {
                        Text(m.hasNext ? "\(m.items.count)+" : "\(m.items.count)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if compact, let first = model?.items.first {
                    Text(first.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if let first = model?.items.first {
                    HStack(alignment: .top, spacing: 10) {
                        Avatar(url: first.avatar, name: first.user, size: 26)
                        Text(first.text)
                            .font(.footnote)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if model?.loading ?? true {
                    Text("Загружаю…").font(.footnote).foregroundStyle(.secondary)
                } else if let error = model?.error {
                    Text(error).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text("Пока никто не написал.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if compact { Spacer(minLength: 0) }
            }
            .frame(maxWidth: .infinity, maxHeight: compact ? .infinity : nil, alignment: .topLeading)
            .foregroundStyle(.primary)
            .padding(12)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.comments")
        .task(id: episode.id) {
            let m = CommentsModel(target: .episode(episode.id))
            model = m
            await m.loadMore()
        }
    }
}

/// Full comments list: for this episode or for the whole title.
struct CommentsSheet: View {
    let episode: Episode
    let animeId: Int?
    let title: String
    @State private var scope = 0
    @State private var episodeModel: CommentsModel
    @State private var animeModel: CommentsModel?
    @Environment(\.dismiss) private var dismiss
    /// Set when it is shown in the iPad's column instead of a sheet.
    var onClose: (() -> Void)?

    init(episode: Episode, animeId: Int?, title: String, onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        self.episode = episode
        self.animeId = animeId
        self.title = title
        _episodeModel = State(initialValue: CommentsModel(target: .episode(episode.id)))
        _animeModel = State(initialValue: animeId.map { CommentsModel(target: .anime($0)) })
    }

    private var current: CommentsModel { scope == 1 ? (animeModel ?? episodeModel) : episodeModel }

    var body: some View {
        NavigationStack {
            List {
                if animeModel != nil {
                    Picker("Комментарии", selection: $scope) {
                        Text(episode.title).tag(0)
                        Text("Весь тайтл").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                }
                ForEach(current.items) { c in
                    CommentRow(comment: c)
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                        .onAppear {
                            if c.id == current.items.last?.id { Task { await current.loadMore() } }
                        }
                }
                if current.loading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowSeparator(.hidden)
                } else if let error = current.error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                        Button("Повторить") { Task { await current.loadMore() } }
                    }
                } else if current.items.isEmpty {
                    Text("Комментариев пока нет.")
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .refreshable { await current.reload() }
            .navigationTitle("Комментарии")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if let onClose {
                        Button(action: onClose) { Image(systemName: "xmark") }
                            .accessibilityLabel("Закрыть")
                    } else {
                        Button("Готово") { dismiss() }
                    }
                }
            }
            .task(id: scope) {
                if current.items.isEmpty { await current.loadMore() }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct CommentRow: View {
    let comment: Comment
    var isReply = false
    @State private var showReplies = false
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Avatar(url: comment.avatar, name: comment.user, size: isReply ? 24 : 34)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(comment.user)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    if let date = comment.date {
                        Text(date, format: .relative(presentation: .named).locale(.ru))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(comment.text)
                    .font(.subheadline)
                    .lineLimit(expanded ? nil : 6)
                    .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
                HStack(spacing: 16) {
                    Label("\(comment.up)", systemImage: "hand.thumbsup")
                    if comment.down > 0 {
                        Label("\(comment.down)", systemImage: "hand.thumbsdown")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)

                if !comment.replies.isEmpty {
                    Button {
                        withAnimation(.snappy) { showReplies.toggle() }
                    } label: {
                        Label("\(comment.replies.count) \(Self.answers(comment.replies.count))",
                              systemImage: showReplies ? "chevron.up" : "chevron.down")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    if showReplies {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(comment.replies) { CommentRow(comment: $0, isReply: true) }
                        }
                        .padding(.top, 4)
                    }
                }
            }
        }
    }

    static func answers(_ n: Int) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return "ответ" }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return "ответа" }
        return "ответов"
    }
}

/// Round avatar with the first letter as a fallback.
struct Avatar: View {
    let url: URL?
    let name: String
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            Circle().fill(Color.accentColor.opacity(0.25))
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.tint)
            if let url {
                RemoteImage(url: url)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
