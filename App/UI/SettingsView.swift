import SwiftUI

struct SettingsView: View {
    @AppStorage(Prefs.Key.quality) private var quality = 0
    @AppStorage(Prefs.Key.favoriteDub) private var favoriteDub = 0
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

    /// The names of the dubs picked before this setting came: from the
    /// episodes watched last.
    private static func learnDubNames() async {
        let store = Store.shared
        guard store.favoriteTeams.contains(where: { store.teamNames[$0] == nil }) else { return }
        for entry in store.history.prefix(8) {
            if let r = try? await API.shared.episode(entry.episodeId) { store.rememberTeams(r.translations) }
            if !store.favoriteTeams.contains(where: { store.teamNames[$0] == nil }) { break }
        }
    }

    /// Dubs picked recently, then every other met, by name.
    private var dubChoices: [(id: Int, name: String)] {
        let store = Store.shared
        var ids = store.favoriteTeams
        if favoriteDub != 0, !ids.contains(favoriteDub) { ids.insert(favoriteDub, at: 0) }
        let recent = ids.compactMap { id in store.teamNames[id].map { (id: id, name: $0) } }
        let others = store.teamNames.filter { !ids.contains($0.key) }
            .map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return recent + others
    }

    var body: some View {
        NavigationStack(path: TabRouter.shared.path(.settings)) {
            VStack(alignment: .leading, spacing: 0) {
                FeedPageHeader("Настройки")
                    .padding(.bottom, 6)
                Form {
                Section("Приложение") {
                    Picker("Вкладка при запуске", selection: $startTab) {
                        ForEach(AppTab.startChoices, id: \.self) { Text($0.title).tag($0.rawValue) }
                    }
                }

                Section("Аккаунт") {
                    if auth.isLoggedIn {
                        LabeledContent("Вы вошли как", value: auth.username ?? "…")
                        Button("Выйти", role: .destructive) { confirmLogout = true }
                    } else {
                        Button("Войти в аккаунт AnimeLib") { showLogin = true }
                    }
                }

                Section {
                    if kiku.isConnected {
                        HStack {
                            Text(kiku.handle.map { "Подключён @\($0)" } ?? "Подключён (\(kiku.accountLabel))")
                            Spacer()
                            if let name = kiku.displayName, !name.isEmpty, kiku.handle != nil {
                                Text(name)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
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
                    Text("Автоматическая отметка досмотренных серий в трекере Kiku (kiku.moe).")
                }

                Section {
                    NavigationLink(value: SettingsRoute.history) {
                        Label("История просмотра", systemImage: "clock")
                    }
                    NavigationLink(value: SettingsRoute.backups) {
                        Label("Резервные копии", systemImage: "externaldrive.badge.timemachine")
                    }
                }

                Section {
                    Picker("Качество", selection: $quality) {
                        Text("Авто").tag(0)
                        ForEach([2160, 1080, 720, 480, 360], id: \.self) { Text(verbatim: "\($0)p").tag($0) }
                    }
                    Picker("Любимая озвучка", selection: $favoriteDub) {
                        Text("Любая").tag(0)
                        ForEach(dubChoices, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Toggle("Следующая серия автоматически", isOn: $autoNext)
                    Toggle("Картинка в картинке", isOn: $pip)
                        .onChange(of: pip) { _, _ in PiPManager.shared.updateSource() }
                    Toggle("Синхронизировать просмотр с сайтом", isOn: $markViewed)
                } header: {
                    Text("Плеер")
                } footer: {
                    Text("Выбранная озвучка запоминается для каждого тайтла. Любимая озвучка ставится первой, а «Новые серии в «Смотрю»» в Ленте ждут серий в ней. Качество «Авто» — лучшее для экрана: на iPhone до 1080p, 4K там не отличить, а запускается он дольше.")
                }

                Section {
                    Picker("Вертикально", selection: $portraitColumns) {
                        Text("Авто").tag(0)
                        ForEach(2...10, id: \.self) { Text("\($0)").tag($0) }
                    }
                    Picker("Горизонтально", selection: $landscapeColumns) {
                        Text("Авто").tag(0)
                        ForEach(2...10, id: \.self) { Text("\($0)").tag($0) }
                    }
                } header: {
                    Text("Обложек в ряд")
                } footer: {
                    Text("Для каталога, поиска и библиотеки. «Авто» — сколько помещается по ширине экрана.")
                }

                Section {
                    Toggle("Переводить названия серий", isOn: Binding(
                        get: { NameTranslator.shared.enabled },
                        set: { NameTranslator.shared.enabled = $0 }))
                } footer: {
                    Text("Названия серий на другом языке переводятся на язык системы встроенным переводчиком Apple, прямо на устройстве. В первый раз система может попросить скачать язык.")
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
                    Text("Сначала берутся отметки с сайта и из открытых баз (AniSkip, AniLibria, Anime-Skip). Если включён поиск по звуку, недостающие отметки дополнительно ищутся по аудио соседних серий.")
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
                    Text("Если каталог не грузится, попробуйте другой сервер API.")
                }

                Section("Отладка") {
                    NavigationLink("Логи", value: SettingsRoute.logs)
                }

                Section {
                    LabeledContent("Версия", value: version)
                } footer: {
                    Text("Неофициальный клиент AnimeLib для личного использования. Внешний вид по мотивам Aidoku.")
                }
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .contentMargins(.bottom, 84, for: .scrollContent)
            // A readable width on an iPad, in the middle, like the system's settings.
            .contentMargins(.horizontal, max((width - 720) / 2, 0), for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .top) {
                TopFadeBar(color: Color(uiColor: .systemGroupedBackground), height: 10)
            }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
            .task { await Self.learnDubNames() }
            .animeDestinations(ns)
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .history: HistoryList(ns: ns)
                case .backups: BackupView()
                case .logs: LogView()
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
                Text("Создайте токен вида kiku_pat_... в настройках аккаунта на kiku.moe.")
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
        .navigationTitle("Логи")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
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
