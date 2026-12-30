import SwiftUI

struct SettingsView: View {
    @AppStorage(Prefs.Key.quality) private var quality = 0
    @AppStorage(Prefs.Key.feedAdult) private var feedAdult = true
    @AppStorage(Prefs.Key.deleteWatchedDownloads) private var deleteWatched = false
    @AppStorage(Prefs.Key.gridColumnsPortrait) private var portraitColumns = 0
    @AppStorage(Prefs.Key.gridColumnsLandscape) private var landscapeColumns = 0
    @AppStorage(Prefs.Key.skipOpening) private var skipOpening = true
    @AppStorage(Prefs.Key.skipEnding) private var skipEnding = false
    @AppStorage(Prefs.Key.skipRecap) private var skipRecap = false
    @AppStorage(Prefs.Key.endingToEnd) private var endingToEnd = false
    @AppStorage(Prefs.Key.detectSkips) private var detectSkips = true
    @AppStorage(Prefs.Key.detectSkipsCellular) private var detectSkipsCellular = false
    @AppStorage(Prefs.Key.autoNext) private var autoNext = true
    @AppStorage(Prefs.Key.pip) private var pip = true
    @AppStorage(Prefs.Key.apiHost) private var apiHost = Config.apiHosts[0]
    @AppStorage(Prefs.Key.startTab) private var startTab = AppTab.feed.rawValue
    @AppStorage(SmartCache.Key.enabled) private var smartPlayback = true
    @AppStorage(Prefs.Key.betaUpdates) private var betaUpdates = false

    @Namespace private var ns

    @State private var width: CGFloat = 0
    private var auth: Auth { Auth.shared }
    private var kiku: KikuSync { KikuSync.shared }

    var body: some View {
        NavigationStack(path: TabRouter.shared.path(.settings)) {
            VStack(alignment: .leading, spacing: 0) {
                Form {
                Section("Аккаунты и синхронизация") {
                    NavigationLink(value: SettingsRoute.animelib) {
                        LabeledContent("AnimeLib", value: auth.isLoggedIn ? (auth.username ?? "…") : "Не вошли")
                    }
                    NavigationLink(value: SettingsRoute.kiku) {
                        LabeledContent("Kiku", value: kiku.isConnected
                                       ? (kiku.handle.map { "@\($0)" } ?? kiku.accountLabel) : "Не подключён")
                    }
                    NavigationLink("Синхронизация", value: SettingsRoute.backups)
                }

                Section {
                    Picker("Качество", selection: $quality) {
                        Text("Авто").tag(0)
                        ForEach([2160, 1080, 720, 480, 360], id: \.self) { Text(verbatim: "\($0)p").tag($0) }
                    }
                    Toggle("Следующая серия автоматически", isOn: $autoNext)
                    Toggle("Картинка в картинке", isOn: $pip)
                        .onChange(of: pip) { _, _ in PiPManager.shared.updateSource() }
                    NavigationLink(value: SettingsRoute.smartPlayback) {
                        LabeledContent("Умное воспроизведение", value: smartPlayback ? "Вкл" : "Выкл")
                    }
                } header: {
                    Text("Просмотр")
                }

                Section {
                    Toggle("Сразу пропускать опенинг", isOn: $skipOpening)
                    Toggle("Сразу пропускать эндинг", isOn: $skipEnding)
                    Toggle("Эндинг до конца серии", isOn: $endingToEnd)
                    Toggle("Сразу пропускать пересказ", isOn: $skipRecap)
                    Toggle("Искать опенинги по звуку", isOn: $detectSkips)
                    if detectSkips {
                        Toggle("И через мобильный интернет", isOn: $detectSkipsCellular)
                    }
                } header: {
                    Text("Пропуски")
                } footer: {
                    Text("Метки только той озвучки, что играет. Чего нет в базах, ищется по звуку. «Эндинг до конца серии»: пропуск эндинга идёт до самого конца видео.")
                }

                Section {
                    Toggle("Удалять просмотренные серии", isOn: $deleteWatched)
                        .onChange(of: deleteWatched) { _, on in
                            if on { DownloadManager.shared.removeWatched() }
                        }
                } header: {
                    Text("Скачанное")
                } footer: {
                    Text("Через 30 минут после просмотра.")
                }

                Section {
                    Picker("Вкладка при запуске", selection: $startTab) {
                        ForEach(AppTab.startChoices, id: \.self) { Text($0.title).tag($0.rawValue) }
                    }
                    Toggle("18+ в Ленте", isOn: $feedAdult)
                    NavigationLink(value: SettingsRoute.covers) {
                        LabeledContent("Обложек в ряд", value: Self.columns(portraitColumns, landscapeColumns))
                    }
                    Toggle("Переводить названия серий", isOn: Binding(
                        get: { NameTranslator.shared.enabled || NameTranslator.shared.preparing },
                        set: { NameTranslator.shared.setOn($0) }))
                } header: {
                    Text("Вид")
                } footer: {
                    Text(NameTranslator.shared.preparing
                         ? "Скачиваются языки для перевода…"
                         : "18+ в «Смотрю» видно всегда. Названия переводит переводчик Apple.")
                }

                Section("Мои данные") {
                    NavigationLink(value: SettingsRoute.history) {
                        Label("История просмотра", systemImage: "clock.arrow.circlepath")
                    }
                }

                Section {
                    LabeledContent("Версия", value: version)
                        .task { await AppUpdate.shared.check() }
                    // The latest one is here already: nothing to download.
                    if AppUpdate.shared.offersDownload { UpdateButton() }
                    Link(destination: WhatsNew.releases) {
                        LabeledContent("Что нового") {
                            Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                    NavigationLink(value: SettingsRoute.network) {
                        LabeledContent("Сервер", value: URL(string: apiHost)?.host ?? apiHost)
                    }
                    NavigationLink("Логи", value: SettingsRoute.logs)
                    NavigationLink(value: SettingsRoute.skipReports) {
                        LabeledContent("Исправленные пропуски", value: "\(SkipReportsView.count)")
                    }
                    .accessibilityIdentifier("settings.skipReports")
                    // Test builds too, offered and installed like the others.
                    Toggle("Получать бета-обновления", isOn: $betaUpdates)
                        .onChange(of: betaUpdates) { _, _ in Task { await AppUpdate.shared.recheck() } }
                        .accessibilityIdentifier("settings.betaUpdates")
                } header: {
                    Text("О программе")
                } footer: {
                    Text("Неофициальный клиент AnimeLib.")
                }
            }
            // Switches in the app's colour, not the system green.
            .tint(.accentColor)
            .contentMargins(.top, 8, for: .scrollContent)
            // A readable width on an iPad, in the middle, like the system's settings.
            // (On a phone the form keeps its own side margins: a zero here
            // would stretch the cards from edge to edge.)
            .modifier(ReadableWidth(width: width))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .tabBarRoom()
            .updateOffered()
            .overlay(alignment: .top) {
                TopFadeBar(color: Color(uiColor: .systemGroupedBackground), height: 10)
            }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .tabTitle("Настройки", color: Color(uiColor: .systemGroupedBackground))
            .logsScreen("Настройки")
            .animeDestinations(ns)
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .history: HistoryList(ns: ns)
                case .backups: SyncView()
                case .versions: VersionsView()
                case .logs: LogView()
                case .smartPlayback: SmartPlaybackView().logsScreen("Умное воспроизведение")
                case .animelib: AnimeLibAccountView()
                case .kiku: KikuAccountView()
                case .covers: CoversSettingsView()
                case .network: NetworkSettingsView()
                case .skipReports: SkipReportsView()
                }
            }
        }
    }

    /// «Авто» or the numbers for the screen upright and on its side.
    static func columns(_ portrait: Int, _ landscape: Int) -> String {
        portrait == 0 && landscape == 0 ? "Авто" : "\(portrait == 0 ? "авто" : String(portrait)) / \(landscape == 0 ? "авто" : String(landscape))"
    }

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}

/// Downloads the newest version and opens «Поделиться» with its file.
private struct UpdateButton: View {
    @State private var frame: CGRect = .zero
    @State private var problem: String?
    private var update: AppUpdate { AppUpdate.shared }

    var body: some View {
        Button {
            Task {
                problem = await update.downloadAndShare(from: frame)
            }
        } label: {
            Text(update.title)
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(update.progress != nil)
        .accessibilityIdentifier("settings.update")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .alert("Не скачалось", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("ОК", role: .cancel) { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }
}

struct LogView: View {
    private var logger: Log { Log.shared }
    @State private var showPrevious = false

    private var shown: [String] { showPrevious ? logger.previous : logger.lines }
    private var shownText: String { showPrevious ? logger.previousText : logger.text }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if shown.isEmpty {
                        Text(showPrevious ? "Лога прошлого запуска нет." : "Пока пусто.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(shown.enumerated()), id: \.offset) { item in
                        Text(item.element)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(item.offset)
                    }
                }
                .padding(12)
            }
            .onAppear { proxy.scrollTo(shown.count - 1, anchor: .bottom) }
            .onChange(of: showPrevious) { _, _ in proxy.scrollTo(shown.count - 1, anchor: .bottom) }
        }
        .safeAreaInset(edge: .top) {
            Picker("Лог", selection: $showPrevious) {
                Text("Сейчас").tag(false)
                Text("Прошлый запуск").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
        }
        .tabBarRoom()
        .navigationTitle("Логи")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarShown()
        .logsScreen("Логи")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = shownText
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                ShareLink(item: shownText)
                if !showPrevious {
                    Button(role: .destructive) {
                        logger.clear()
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
    }
}

/// Centres a form at a readable width on a wide screen; leaves it alone on a phone.
private struct ReadableWidth: ViewModifier {
    let width: CGFloat
    func body(content: Content) -> some View {
        if width > 760 {
            content.contentMargins(.horizontal, (width - 720) / 2, for: .scrollContent)
        } else {
            content
        }
    }
}


/// One of the settings' inner pages: the same look as the main one.
private struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Form { content() }
            .tint(.accentColor)
            .tabBarRoom()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarShown()
            .logsScreen(title)
    }
}

/// The AnimeLib account: who is signed in and what goes to the site.
struct AnimeLibAccountView: View {
    @AppStorage(Prefs.Key.markViewed) private var markViewed = true
    @State private var showLogin = false
    @State private var confirmLogout = false
    private var auth: Auth { Auth.shared }

    var body: some View {
        SettingsPage(title: "AnimeLib") {
            Section {
                if auth.isLoggedIn {
                    LabeledContent("Аккаунт", value: auth.username ?? "…")
                    Toggle("Синхронизировать просмотр с сайтом", isOn: $markViewed)
                    Button("Выйти", role: .destructive) { confirmLogout = true }
                } else {
                    Button("Войти в аккаунт AnimeLib") { showLogin = true }
                }
            } footer: {
                Text("Со входом открывается плеер AnimeLib.")
            }
        }
        .sheet(isPresented: $showLogin) { LoginView().solidSheet() }
        .confirmationDialog("Выйти из аккаунта?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Выйти", role: .destructive) { auth.logout() }
        }
    }
}

/// The Kiku account: watched episodes are marked there.
struct KikuAccountView: View {
    @AppStorage(Prefs.Key.kikuScrobble) private var kikuScrobble = true
    @State private var confirmKikuLogout = false
    @State private var showKikuPAT = false
    @State private var kikuPAT = ""
    @State private var kikuConnectingPAT = false
    @State private var kikuError: String?
    private var kiku: KikuSync { KikuSync.shared }

    var body: some View {
        SettingsPage(title: "Kiku") {
            Section {
                if kiku.isConnected {
                    LabeledContent("Аккаунт", value: kiku.handle.map { "@\($0)" } ?? kiku.accountLabel)
                    Toggle("Отмечать просмотренные серии в Kiku", isOn: $kikuScrobble)
                    Button("Отключить", role: .destructive) { confirmKikuLogout = true }
                } else {
                    Button {
                        Task {
                            do {
                                try await kiku.connectWithOAuth()
                            } catch {
                                kikuError = error.localizedDescription
                            }
                        }
                    } label: {
                        HStack {
                            Text("Подключить Kiku")
                            if kiku.isAuthorizing {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(kiku.isAuthorizing || kikuConnectingPAT)

                    Button("Подключить по личному ключу (PAT)") {
                        kikuPAT = ""
                        showKikuPAT = true
                    }
                    .disabled(kiku.isAuthorizing || kikuConnectingPAT)
                }
            } footer: {
                Text("Досмотренные серии отмечаются в Kiku сами.")
            }
        }
        .confirmationDialog("Отключить Kiku?", isPresented: $confirmKikuLogout, titleVisibility: .visible) {
            Button("Отключить", role: .destructive) {
                Task { await kiku.disconnect() }
            }
        }
        .alert("Личный ключ Kiku", isPresented: $showKikuPAT) {
            TextField("kiku_pat_...", text: $kikuPAT)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Отмена", role: .cancel) { kikuPAT = "" }
            Button("Подключить") {
                let raw = kikuPAT
                kikuPAT = ""
                kikuConnectingPAT = true
                Task {
                    defer { kikuConnectingPAT = false }
                    do {
                        try await kiku.connectWithPAT(raw)
                    } catch {
                        kikuError = error.localizedDescription
                    }
                }
            }
        } message: {
            Text("Токен kiku_pat_… — в настройках аккаунта на kiku.moe.")
        }
        .alert("Kiku", isPresented: Binding(get: { kikuError != nil }, set: { if !$0 { kikuError = nil } })) {
            Button("ОК", role: .cancel) { kikuError = nil }
        } message: {
            Text(kikuError ?? "")
        }
    }
}

/// How many covers stand in a row.
struct CoversSettingsView: View {
    @AppStorage(Prefs.Key.gridColumnsPortrait) private var portraitColumns = 0
    @AppStorage(Prefs.Key.gridColumnsLandscape) private var landscapeColumns = 0

    var body: some View {
        SettingsPage(title: "Обложек в ряд") {
            Section {
                Picker("Экран прямо", selection: $portraitColumns) {
                    Text("Авто").tag(0)
                    ForEach(2...10, id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("Экран боком", selection: $landscapeColumns) {
                    Text("Авто").tag(0)
                    ForEach(2...10, id: \.self) { Text("\($0)").tag($0) }
                }
            } footer: {
                Text("«Авто» — по ширине экрана.")
            }
        }
    }
}

/// Where the app asks for the catalogue and the site.
struct NetworkSettingsView: View {
    @AppStorage(Prefs.Key.apiHost) private var apiHost = Config.apiHosts[0]
    @AppStorage(Prefs.Key.site) private var site = Prefs.defaultSite

    var body: some View {
        SettingsPage(title: "Сервер") {
            Section {
                Picker("Сервер API", selection: $apiHost) {
                    ForEach(Config.apiHosts, id: \.self) { Text(URL(string: $0)?.host ?? $0).tag($0) }
                }
                TextField("Адрес сайта", text: $site)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } footer: {
                Text("Не грузится каталог — смените сервер.")
            }
        }
    }
}
