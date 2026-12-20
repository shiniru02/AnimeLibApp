import SwiftUI

struct SettingsView: View {
    @AppStorage(Prefs.Key.quality) private var quality = 0
    @AppStorage(Prefs.Key.feedAdult) private var feedAdult = true
    @AppStorage(Prefs.Key.deleteWatchedDownloads) private var deleteWatched = false
    @AppStorage(Prefs.Key.gridColumnsPortrait) private var portraitColumns = 0
    @AppStorage(Prefs.Key.gridColumnsLandscape) private var landscapeColumns = 0
    @AppStorage(Prefs.Key.skipOpening) private var skipOpening = true
    @AppStorage(Prefs.Key.skipEnding) private var skipEnding = false
    @AppStorage(Prefs.Key.detectSkips) private var detectSkips = false
    @AppStorage(Prefs.Key.detectSkipsCellular) private var detectSkipsCellular = false
    @AppStorage(Prefs.Key.autoNext) private var autoNext = true
    @AppStorage(Prefs.Key.markViewed) private var markViewed = true
    @AppStorage(Prefs.Key.pip) private var pip = true
    @AppStorage(Prefs.Key.apiHost) private var apiHost = Config.apiHosts[0]
    @AppStorage(Prefs.Key.site) private var site = Prefs.defaultSite
    @AppStorage(Prefs.Key.startTab) private var startTab = AppTab.feed.rawValue
    @AppStorage(Prefs.Key.kikuScrobble) private var kikuScrobble = true
    @AppStorage(SmartCache.Key.enabled) private var smartPlayback = true

    @Namespace private var ns
    @State private var showLogin = false
    @State private var confirmLogout = false
    @State private var confirmKikuLogout = false
    @State private var showKikuPAT = false
    @State private var kikuPAT = ""
    @State private var kikuConnectingPAT = false
    @State private var kikuError: String?

    @State private var width: CGFloat = 0
    private var auth: Auth { Auth.shared }
    private var kiku: KikuSync { KikuSync.shared }

    var body: some View {
        NavigationStack(path: TabRouter.shared.path(.settings)) {
            VStack(alignment: .leading, spacing: 0) {
                Form {
                Section("Приложение") {
                    Picker("Вкладка при запуске", selection: $startTab) {
                        ForEach(AppTab.startChoices, id: \.self) { Text($0.title).tag($0.rawValue) }
                    }
                }

                // Both accounts alike: the service as the header, «Аккаунт» and
                // the name, then the red way out.
                Section("AnimeLib") {
                    if auth.isLoggedIn {
                        LabeledContent("Аккаунт", value: auth.username ?? "…")
                        Toggle("Синхронизировать просмотр с сайтом", isOn: $markViewed)
                        Button("Выйти", role: .destructive) { confirmLogout = true }
                    } else {
                        Button("Войти в аккаунт AnimeLib") { showLogin = true }
                    }
                }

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
                } header: {
                    Text("Kiku")
                } footer: {
                    Text("Досмотренные серии отмечаются в Kiku сами.")
                }

                Section {
                    NavigationLink(value: SettingsRoute.history) {
                        Label("История просмотра", systemImage: "clock.arrow.circlepath")
                    }
                    NavigationLink(value: SettingsRoute.backups) {
                        Label("Полная синхронизация", systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                Section {
                    Picker("Качество", selection: $quality) {
                        Text("Авто").tag(0)
                        ForEach([2160, 1080, 720, 480, 360], id: \.self) { Text(verbatim: "\($0)p").tag($0) }
                    }
                    NavigationLink(value: SettingsRoute.smartPlayback) {
                        LabeledContent("Умное воспроизведение", value: smartPlayback ? "Вкл" : "Выкл")
                    }
                    Toggle("Следующая серия автоматически", isOn: $autoNext)
                    Toggle("Картинка в картинке", isOn: $pip)
                        .onChange(of: pip) { _, _ in PiPManager.shared.updateSource() }
                } header: {
                    Text("Плеер")
                } footer: {
                    Text("Озвучка запоминается для каждого тайтла, любимая (★ в плеере) идёт первой. «Авто» — до 1080p на iPhone.")
                }

                Section {
                    Toggle("Удалять просмотренные серии", isOn: $deleteWatched)
                        .onChange(of: deleteWatched) { _, on in
                            if on { DownloadManager.shared.removeWatched() }
                        }
                } header: {
                    Text("Скачанное")
                } footer: {
                    Text("Скачанная серия удаляется с телефона, когда она просмотрена: досмотрена или отмечена «Просмотрено». Серия, которая сейчас играет, удаляется после перехода к следующей или закрытия плеера.")
                }

                Section {
                    Toggle("18+ в Ленте", isOn: $feedAdult)
                } header: {
                    Text("Лента")
                } footer: {
                    Text("Показывать 18+ в подборках. «Смотрю» видно всегда.")
                }

                Section {
                    Picker("Экран прямо", selection: $portraitColumns) {
                        Text("Авто").tag(0)
                        ForEach(2...10, id: \.self) { Text("\($0)").tag($0) }
                    }
                    Picker("Экран боком", selection: $landscapeColumns) {
                        Text("Авто").tag(0)
                        ForEach(2...10, id: \.self) { Text("\($0)").tag($0) }
                    }
                } header: {
                    Text("Обложек в ряд")
                } footer: {
                    Text("Сколько обложек помещается в ряд в каталоге, поиске и библиотеке, когда устройство стоит прямо и когда повёрнуто боком. «Авто» — по ширине экрана.")
                }

                Section {
                    Toggle("Переводить названия серий", isOn: Binding(
                        get: { NameTranslator.shared.enabled || NameTranslator.shared.preparing },
                        set: { NameTranslator.shared.setOn($0) }))
                } footer: {
                    Text(NameTranslator.shared.preparing
                         ? "Скачиваются языки для перевода…"
                         : "Переводчиком Apple на устройстве. При включении предложит скачать языки.")
                }

                Section {
                    Toggle("Сразу пропускать опенинг", isOn: $skipOpening)
                    Toggle("Сразу пропускать эндинг", isOn: $skipEnding)
                    Toggle("Искать опенинги по звуку", isOn: $detectSkips)
                    if detectSkips {
                        Toggle("И через мобильный интернет", isOn: $detectSkipsCellular)
                    }
                } header: {
                    Text("Опенинги и эндинги")
                } footer: {
                    Text("Отметки с сайта, AniSkip, AniLibria и Anime-Skip; недостающие — по звуку, если включено.")
                }

                Section {
                    Picker("Сервер API", selection: $apiHost) {
                        ForEach(Config.apiHosts, id: \.self) { Text(URL(string: $0)?.host ?? $0).tag($0) }
                    }
                    TextField("Адрес сайта", text: $site)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Сеть")
                } footer: {
                    Text("Если каталог не грузится — смените сервер.")
                }

                Section("Отладка") {
                    NavigationLink("Логи", value: SettingsRoute.logs)
                }

                Section {
                    LabeledContent("Версия", value: version)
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
                case .backups: BackupView()
                case .logs: LogView()
                case .smartPlayback: SmartPlaybackView().logsScreen("Умное воспроизведение")
                }
            }
            .sheet(isPresented: $showLogin) { LoginView() }
            .confirmationDialog("Выйти из аккаунта?", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("Выйти", role: .destructive) { auth.logout() }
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

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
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
