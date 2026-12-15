import AVKit
import SwiftUI
import WebKit

/// Watch screen: the system iOS player on top, then the title, dub and
/// quality, comments, a row of episodes with frames and other seasons.
struct PlayerScreen: View {
    let model: PlayerModel
    @State private var showLogin = false
    @State private var showEpisodes = false
    @State private var showComments = false
    @State private var related: [RelatedTitle] = []
    @State private var openRelated: RelatedTitle?
    @Environment(\.verticalSizeClass) private var vSize

    private var auth: Auth { Auth.shared }
    private var nowPlaying: NowPlaying { NowPlaying.shared }
    private var landscape: Bool { vSize == .compact }

    var body: some View {
        VStack(spacing: 0) {
            video
            if !landscape {
                ScrollView {
                    info
                }
                .scrollIndicators(.hidden)
            }
        }
        .background(landscape ? Color.black : Color(uiColor: .systemBackground))
        .statusBarHidden(landscape && nowPlaying.expanded)
        .persistentSystemOverlays(landscape && nowPlaying.expanded ? .hidden : .automatic)
        .task { await model.start() }
        .task { await loadRelated() }
        .onAppear { model.screenAppeared() }
        .sheet(isPresented: $showLogin, onDismiss: {
            if auth.isLoggedIn { Task { await model.load(model.episode, resume: true) } }
        }) {
            LoginView()
        }
        .sheet(isPresented: $showEpisodes) {
            EpisodePickerSheet(model: model)
        }
        .sheet(isPresented: $showComments) {
            CommentsSheet(episode: model.episode, animeId: model.animeId, title: model.anime.title)
        }
        .sheet(item: $openRelated) { r in
            RelatedTitleSheet(anime: r.anime)
        }
    }

    // MARK: Video

    private var isNative: Bool { model.mode == .native }

    private var video: some View {
        ZStack {
            Color.black
            // Always in place, so picture in picture survives episode changes.
            SystemPlayer(model: model, canCollapse: !landscape)
                .opacity(isNative ? 1 : 0)
                .allowsHitTesting(isNative)
            switch model.mode {
            case .loading:
                ProgressView().tint(.white).controlSize(.large)
            case .native:
                EmptyView()
            case .kodik(let url):
                KodikView(url: url, model: model)
            case .message(let text):
                VStack(spacing: 12) {
                    Image(systemName: "play.slash")
                        .font(.largeTitle)
                    Text(text)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    if !auth.isLoggedIn {
                        Button("Войти") { showLogin = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .foregroundStyle(.white)
                .padding()
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if model.inOpening && !Prefs.skipOpening && isNative {
                Button {
                    model.skipOpening()
                } label: {
                    Label("Пропустить опенинг", systemImage: "forward.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .glass(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 14)
                .padding(.bottom, 64)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .overlay(alignment: .top) {
            if let notice = model.notice {
                Text(notice)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glass(Capsule())
                    .padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        withAnimation { model.clearNotice() }
                    }
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.25), value: model.inOpening)
        .animation(.easeInOut(duration: 0.25), value: model.notice)
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: landscape ? .infinity : nil)
        .ignoresSafeArea(edges: landscape ? .all : [])
        // Kodik, loading and messages: the system player catches the swipe itself.
        .simultaneousGesture(isNative || landscape ? nil : collapseDrag)
    }

    /// Swipe down, as in YouTube, to shrink the player into the corner.
    private var collapseDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in
                guard v.translation.height > abs(v.translation.width) else { return }
                nowPlaying.dragChanged(v.translation.height)
            }
            .onEnded { v in
                nowPlaying.dragEnded(v.translation.height, velocity: v.velocity.height)
            }
    }

    // MARK: Info under the video

    private var episodeLine: String {
        var line = model.episode.label
        if let at = model.resumedAt {
            line += " · продолжаем с \(Timecode.display(at))"
            if model.resumedFromSite { line += ", как на сайте" }
        }
        return line
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.anime.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    Text(episodeLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 0)
                Button {
                    nowPlaying.collapse()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Свернуть")
            }

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    dubMenu
                    qualityMenu
                }
            }
            .scrollIndicators(.hidden)

            if !auth.isLoggedIn {
                Button { showLogin = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.title2)
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Войти в AnimeLib")
                                .font(.subheadline.weight(.semibold))
                            Text("Плеер AnimeLib с выбором озвучки и продолжение с сайта работают после входа.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            CommentsPreview(episode: model.episode) { showComments = true }

            if model.episodes.count > 1 {
                EpisodeStrip(model: model) { showEpisodes = true }
                    .padding(.horizontal, -16)
            }

            if !related.isEmpty {
                RelatedRow(items: related) { r in
                    model.player.pause()
                    openRelated = r
                }
                .padding(.horizontal, -16)
            }
        }
        .padding(16)
    }

    private func loadRelated() async {
        do {
            let items = try await API.shared.franchise(of: model.anime)
            withAnimation { related = items }
        } catch {
            log("Связанные тайтлы: \(error.localizedDescription)")
        }
    }

    private var dubMenu: some View {
        Menu {
            if !model.nativeTranslations.isEmpty {
                Section("Плеер AnimeLib") {
                    ForEach(model.nativeTranslations) { dubButton($0) }
                }
            }
            if !model.kodikTranslations.isEmpty {
                Section("Kodik") {
                    ForEach(model.kodikTranslations) { dubButton($0) }
                }
            }
        } label: {
            PickerChip(icon: "waveform", title: model.current?.team ?? "Озвучка")
        }
        .disabled(model.translations.isEmpty)
    }

    private func dubButton(_ t: Translation) -> some View {
        Button {
            Task { await model.select(t) }
        } label: {
            let name = TranslationPicker.isFavorite(t) ? "★ \(t.team)" : t.team
            if t == model.current {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
            Text(t.detail)
        }
    }

    @ViewBuilder
    private var qualityMenu: some View {
        if let t = model.current, t.isNative, t.qualities.count > 1 {
            Menu {
                // A picker keeps one column for the checkmark, so the labels line up;
                // verbatim text, so 1080 isn't shown as "1 080".
                Picker("Качество", selection: Binding(
                    get: { model.quality ?? 0 },
                    set: { q in Task { await model.setQuality(q) } }
                )) {
                    ForEach(t.qualities, id: \.quality) { q in
                        Text(verbatim: "\(q.quality)p").tag(q.quality)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                PickerChip(icon: "sparkles.tv", title: model.quality.map { "\($0)p" } ?? "Качество")
            }
        }
    }
}

// MARK: - System player

/// The iOS player itself (the same one Safari shows): volume, speed,
/// subtitles, picture in picture, AirPlay and full screen come from the system.
struct SystemPlayer: UIViewControllerRepresentable {
    let model: PlayerModel
    var canCollapse = true

    func makeCoordinator() -> SystemPlayerCoordinator { SystemPlayerCoordinator(model: model) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = model.player
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.entersFullScreenWhenPlaybackBegins = false
        vc.exitsFullScreenWhenPlaybackEnds = false
        vc.updatesNowPlayingInfoCenter = true
        vc.videoGravity = .resizeAspect
        vc.view.backgroundColor = .black
        vc.delegate = context.coordinator
        context.coordinator.controller = vc

        // A downward swipe on the video shrinks the player (the system
        // controls keep their own taps and the scrubber its sideways drag).
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(SystemPlayerCoordinator.pan(_:)))
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        vc.view.addGestureRecognizer(pan)

        // Subtitles from the site are separate files, so they are drawn over
        // the video here; this layer goes to full screen with the video.
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 1
        label.layer.shadowRadius = 2
        label.layer.shadowOffset = .zero
        label.isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        if let overlay = vc.contentOverlayView {
            overlay.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                label.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -16),
                label.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -14),
            ])
        }
        model.subtitleSink = { [weak label] text in
            label?.text = text
            label?.isHidden = text == nil
        }
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== model.player { vc.player = model.player }
        context.coordinator.canCollapse = canCollapse
    }
}

/// Not tied to the main actor in its declaration: AVKit may or may not mark
/// this delegate so, and its calls always arrive on the main thread.
final class SystemPlayerCoordinator: NSObject, AVPlayerViewControllerDelegate, UIGestureRecognizerDelegate {
    let model: PlayerModel
    var controller: AVPlayerViewController?
    var canCollapse = true

    init(model: PlayerModel) { self.model = model }

    @objc func pan(_ g: UIPanGestureRecognizer) {
        let dy = g.translation(in: g.view?.window).y
        MainActor.assumeIsolated {
            switch g.state {
            case .changed:
                NowPlaying.shared.dragChanged(dy)
            case .ended:
                NowPlaying.shared.dragEnded(dy, velocity: g.velocity(in: g.view?.window).y)
            case .cancelled, .failed:
                NowPlaying.shared.dragEnded(0, velocity: 0)
            default:
                break
            }
        }
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard canCollapse, let pan = g as? UIPanGestureRecognizer, let view = pan.view,
              let window = view.window else { return false }
        // Not in the system full screen, where its own swipe closes full screen.
        guard view.bounds.height < window.bounds.height * 0.6 else { return false }
        let v = pan.velocity(in: view)
        return v.y > 0 && v.y > abs(v.x) * 1.5
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(_ c: AVPlayerViewController) -> Bool {
        false
    }

    func playerViewControllerWillStartPictureInPicture(_ c: AVPlayerViewController) {
        MainActor.assumeIsolated {
            model.inPictureInPicture = true
            // Keep the video alive even if the watch screen is closed.
            PictureInPictureKeeper.shared.hold(self)
        }
        log("Картинка в картинке: старт")
    }

    func playerViewController(_ c: AVPlayerViewController, failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated {
            model.inPictureInPicture = false
            PictureInPictureKeeper.shared.release(self)
        }
        log("Картинка в картинке не запустилась: \(error.localizedDescription)")
    }

    func playerViewControllerDidStopPictureInPicture(_ c: AVPlayerViewController) {
        MainActor.assumeIsolated {
            model.pictureInPictureStopped()
            PictureInPictureKeeper.shared.release(self)
        }
        log("Картинка в картинке: стоп")
    }

    func playerViewController(_ c: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        let open = MainActor.assumeIsolated { () -> Bool in
            guard !model.isScreenClosed else { return false }
            // Back from picture in picture: show the full watch screen again.
            if NowPlaying.shared.model === model { NowPlaying.shared.expand() }
            return true
        }
        completionHandler(open)
    }
}

/// Holds the video while picture in picture runs, so closing the watch
/// screen doesn't stop the floating video.
@MainActor
final class PictureInPictureKeeper {
    static let shared = PictureInPictureKeeper()
    private var held: [SystemPlayerCoordinator] = []

    func hold(_ c: SystemPlayerCoordinator) {
        if !held.contains(where: { $0 === c }) { held.append(c) }
    }

    func release(_ c: SystemPlayerCoordinator) {
        held.removeAll { $0 === c }
    }
}

// MARK: - Episode row

/// YouTube-style row of episodes with frames, scrolled to the one playing.
struct EpisodeStrip: View {
    let model: PlayerModel
    let showAll: () -> Void

    private var sync: SiteSync { SiteSync.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Серии")
                    .font(.headline)
                Spacer()
                Button(action: showAll) {
                    Text("\(model.episode.number) из \(model.episodes.count) · Все")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(model.episodes) { ep in
                            Button {
                                guard ep != model.episode else { return }
                                Task { await model.load(ep, resume: true) }
                            } label: {
                                card(ep)
                            }
                            .buttonStyle(.plain)
                            .id(ep.id)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .task(id: model.episode.id) {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    withAnimation { proxy.scrollTo(model.episode.id, anchor: .leading) }
                }
            }
        }
    }

    private func card(_ ep: Episode) -> some View {
        let isCurrent = ep == model.episode
        let watched = sync.isWatched(ep, slug: model.anime.slug, episodes: model.episodes)
        let fraction: Double? = isCurrent
            ? (model.length > 0 ? model.position / model.length : nil)
            : Store.shared.progress[ep.id].flatMap { $0.watched ? nil : $0.fraction }
        return VStack(alignment: .leading, spacing: 6) {
            EpisodeThumb(episodeId: ep.id, fallback: model.anime.cover)
                .frame(width: 252, height: 142)
                .overlay(alignment: .topLeading) {
                    if isCurrent {
                        Text("СЕЙЧАС")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottom) {
                    if watched && !isCurrent {
                        Rectangle().fill(Color.accentColor).frame(height: 3)
                    } else if let fraction, fraction > 0.01 {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.white.opacity(0.3))
                                Rectangle().fill(Color.accentColor).frame(width: g.size.width * min(fraction, 1))
                            }
                        }
                        .frame(height: 3)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
            Text(ep.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(status(ep, isCurrent: isCurrent, watched: watched))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 252)
        .contentShape(Rectangle())
    }

    private func status(_ ep: Episode, isCurrent: Bool, watched: Bool) -> String {
        if isCurrent {
            if model.length > 0 {
                let left = Int((model.length - model.position) / 60)
                return left > 0 ? "Осталось \(left) мин" : "Заканчивается"
            }
            return "Смотрите сейчас"
        }
        if watched { return "✓ Просмотрена" }
        if ep == model.next { return "Следующая" }
        return ep.name ?? " "
    }
}

// MARK: - Other seasons

struct RelatedTitle: Identifiable, Hashable {
    let label: String
    let anime: Anime
    var isCurrent = false
    var id: String { anime.slug }
}

private struct RelationLink {
    enum Kind { case prequel, sequel, other }
    let kind: Kind
    let label: String
    let anime: Anime
}

extension API {
    /// Sequels, prequels and the like: GET /anime/{slug}/relations.
    fileprivate func relationLinks(_ slug: String) async throws -> [RelationLink] {
        let d = try await call("/anime/\(slug)/relations").data
        var seen = Set<String>()
        return d.array.compactMap { r -> RelationLink? in
            let m = r["media"]
            let isAnime = m["model"].string == "anime" || m["site"].int == Config.siteId
            guard isAnime, let anime = Anime(m), anime.slug != slug else { return nil }
            let label = r["related_type"]["label"].string ?? ""
            let id = r["related_type"]["id"].int
            // The site sends some links twice.
            guard seen.insert("\(label)|\(anime.slug)").inserted else { return nil }
            let kind: RelationLink.Kind = id == 3 || label == "Предыстория" ? .prequel
                : id == 4 || label == "Продолжение" ? .sequel : .other
            return RelationLink(kind: kind, label: label, anime: anime)
        }
    }

    /// Every season of the franchise in order, with this title among them,
    /// then the other related titles (films, spin-offs). The site itself only
    /// links each season to the one before and after it, so the chain is
    /// walked step by step through those links.
    func franchise(of anime: Anime) async throws -> [RelatedTitle] {
        if let cached = await FranchiseCache.shared.get(anime.slug) { return cached }
        var place: [String: Int] = [anime.slug: 0]
        var titles: [String: Anime] = [anime.slug: anime]
        var others: [RelatedTitle] = []
        var frontier = [anime.slug]
        var first = true

        while !frontier.isEmpty, titles.count < 30 {
            let batch = frontier
            frontier = []
            var found: [(String, [RelationLink])] = []
            if first {
                found = [(anime.slug, try await relationLinks(anime.slug))]
                first = false
            } else {
                found = await withTaskGroup(of: (String, [RelationLink]).self) { group in
                    for slug in batch {
                        group.addTask { (slug, (try? await self.relationLinks(slug)) ?? []) }
                    }
                    var out: [(String, [RelationLink])] = []
                    for await r in group { out.append(r) }
                    return out
                }
            }
            for (slug, links) in found {
                guard let at = place[slug] else { continue }
                for l in links {
                    switch l.kind {
                    case .prequel, .sequel:
                        guard place[l.anime.slug] == nil else { continue }
                        place[l.anime.slug] = at + (l.kind == .sequel ? 1 : -1)
                        titles[l.anime.slug] = l.anime
                        frontier.append(l.anime.slug)
                    case .other:
                        if slug == anime.slug { others.append(RelatedTitle(label: l.label, anime: l.anime)) }
                    }
                }
            }
        }

        let chain = titles.values.sorted {
            let a = place[$0.slug] ?? 0, b = place[$1.slug] ?? 0
            return a != b ? a < b : ($0.year ?? "") < ($1.year ?? "")
        }
        var season = 0
        var result = chain.map { a -> RelatedTitle in
            var label = a.type ?? ""
            if a.type == "TV Сериал" {
                season += 1
                label = "Сезон \(season)"
            }
            return RelatedTitle(label: label, anime: a, isCurrent: a.slug == anime.slug)
        }
        if result.count == 1 { result = [] }
        result += others.filter { titles[$0.anime.slug] == nil }
        log("Сезоны \(anime.slug): в цепочке \(chain.count), другое связанное \(others.count)")
        await FranchiseCache.shared.set(anime.slug, result)
        return result
    }
}

private actor FranchiseCache {
    static let shared = FranchiseCache()
    private var items: [String: [RelatedTitle]] = [:]
    func get(_ slug: String) -> [RelatedTitle]? { items[slug] }
    func set(_ slug: String, _ value: [RelatedTitle]) { items[slug] = value }
}

struct RelatedRow: View {
    let items: [RelatedTitle]
    let open: (RelatedTitle) -> Void

    private var hasSeasons: Bool { items.contains(where: \.isCurrent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(hasSeasons ? "Все сезоны" : "Связанное")
                .font(.headline)
                .padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(items) { r in
                            Button { open(r) } label: { card(r) }
                                .buttonStyle(.plain)
                                .disabled(r.isCurrent)
                                .id(r.id)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .task(id: items.count) {
                    guard let cur = items.first(where: \.isCurrent) else { return }
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    proxy.scrollTo(cur.id, anchor: .center)
                }
            }
        }
    }

    private func card(_ r: RelatedTitle) -> some View {
        HStack(spacing: 10) {
            CoverView(url: r.anime.thumb ?? r.anime.cover, cornerRadius: 6)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.anime.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(r.isCurrent ? [r.label, "смотрите сейчас"].filter { !$0.isEmpty }.joined(separator: " · ")
                     : [r.label, r.anime.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(r.isCurrent ? Color.accentColor : .secondary)
                    .lineLimit(1)
            }
            .frame(width: 130, alignment: .leading)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            if r.isCurrent {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
    }
}

/// A related title opened from the watch screen.
struct RelatedTitleSheet: View {
    let anime: Anime
    @Namespace private var namespace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AnimeDetailView(anime: anime, namespace: namespace)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }
                    }
                }
        }
    }
}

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
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .contentShape(Capsule())
    }
}

extension View {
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
                Text(ep.title)
                    .font(.body.weight(ep == model.episode ? .semibold : .regular))
                    .foregroundStyle(ep == model.episode ? Color.accentColor : .primary)
                if let name = ep.name, !name.isEmpty {
                    Text(name)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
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

/// Kodik's own web player, embedded in a small page on the site's address,
/// the same way the site does it. Its messages give the playback time, so
/// "Продолжить" works for Kodik too.
struct KodikView: UIViewRepresentable {
    let url: URL
    let model: PlayerModel

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var loaded: URL?
        let model: PlayerModel
        var resumed = false

        init(model: PlayerModel) { self.model = model }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // Keep ads and pop-ups out: only the player's own frames may navigate.
            if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false {
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let key = body["key"] as? String else { return }
            let value = (body["value"] as? NSNumber)?.doubleValue
                ?? ((body["value"] as? [String: Any])?["time"] as? NSNumber)?.doubleValue
            switch key {
            case "kodik_player_time_update":
                if let value { model.kodikTime(value) }
            case "kodik_player_duration_update":
                if let value {
                    model.kodikDuration(value)
                    resumeIfNeeded(message.webView)
                }
            case "kodik_player_video_ended":
                model.kodikEnded()
            default:
                break
            }
        }

        private func resumeIfNeeded(_ web: WKWebView?) {
            guard !resumed, let at = model.kodikResume, at > 10, let web else { return }
            resumed = true
            model.kodikResume = nil
            log("Kodik: продолжаю с \(Int(at)) с")
            web.evaluateJavaScript("kodikSeek(\(Int(at)))", completionHandler: nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        // Off: when Kodik's video starts, iOS opens it in the system player,
        // the same one the AnimeLib player uses.
        cfg.allowsInlineMediaPlayback = false
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.userContentController.add(WeakMessageHandler(context.coordinator), name: "kodik")
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.customUserAgent = Config.userAgent
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        load(web, context)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        if context.coordinator.loaded != url { load(web, context) }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "kodik")
    }

    private func load(_ web: WKWebView, _ context: Context) {
        context.coordinator.loaded = url
        context.coordinator.resumed = false
        let src = url.absoluteString
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        let html = """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <meta name="referrer" content="origin">
        <style>html,body{margin:0;padding:0;height:100%;background:#000;overflow:hidden}iframe{border:0;width:100%;height:100%}</style>
        </head><body>
        <iframe id="k" src="\(src)" allow="autoplay; fullscreen; picture-in-picture" allowfullscreen></iframe>
        <script>
        window.addEventListener('message', function (e) {
          var d = e.data;
          if (typeof d === 'string') { try { d = JSON.parse(d); } catch (_) { return; } }
          if (d && typeof d.key === 'string' && d.key.indexOf('kodik_player') === 0) {
            window.webkit.messageHandlers.kodik.postMessage({ key: d.key, value: d.value === undefined ? null : d.value });
          }
        });
        function kodikSeek(s) {
          document.getElementById('k').contentWindow.postMessage({ key: 'kodik_player_api', value: { method: 'seek', seconds: s } }, '*');
        }
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: Prefs.site + "/"))
    }
}

/// WKUserContentController keeps its handlers strongly; this breaks the cycle.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
