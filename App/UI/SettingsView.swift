import SwiftUI

struct SettingsView: View {
    @AppStorage(Prefs.Key.quality) private var quality = 0
    @AppStorage(Prefs.Key.translationType) private var translationType = 2
    @AppStorage(Prefs.Key.subtitles) private var subtitles = true
    @AppStorage(Prefs.Key.skipOpening) private var skipOpening = false
    @AppStorage(Prefs.Key.autoNext) private var autoNext = true
    @AppStorage(Prefs.Key.markViewed) private var markViewed = true
    @AppStorage(Prefs.Key.apiHost) private var apiHost = Config.apiHosts[0]
    @AppStorage(Prefs.Key.site) private var site = Prefs.defaultSite

    @State private var showLogin = false
    @State private var confirmLogout = false

    private var auth: Auth { Auth.shared }

    var body: some View {
        NavigationStack {
            Form {
                Section("Аккаунт") {
                    if auth.isLoggedIn {
                        LabeledContent("Вы вошли как", value: auth.username ?? "…")
                        Button("Выйти", role: .destructive) { confirmLogout = true }
                    } else {
                        Button("Войти в аккаунт AnimeLib") { showLogin = true }
                    }
                }

                Section {
                    Picker("Качество", selection: $quality) {
                        Text("Лучшее").tag(0)
                        ForEach([2160, 1080, 720, 480, 360], id: \.self) { Text("\($0)p").tag($0) }
                    }
                    Picker("Сначала показывать", selection: $translationType) {
                        Text("Озвучку").tag(2)
                        Text("Субтитры").tag(1)
                        Text("Всё подряд").tag(0)
                    }
                    Toggle("Показывать субтитры", isOn: $subtitles)
                    Toggle("Пропускать опенинг", isOn: $skipOpening)
                    Toggle("Следующая серия автоматически", isOn: $autoNext)
                    Toggle("Отмечать просмотр на сайте", isOn: $markViewed)
                } header: {
                    Text("Плеер")
                } footer: {
                    Text("Выбранная озвучка запоминается для каждого тайтла.")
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
                    NavigationLink("Логи") { LogView() }
                }

                Section {
                    LabeledContent("Версия", value: version)
                } footer: {
                    Text("Неофициальный клиент AnimeLib для личного использования. Внешний вид по мотивам Aidoku.")
                }
            }
            .navigationTitle("Настройки")
            .sheet(isPresented: $showLogin) { LoginView() }
            .confirmationDialog("Выйти из аккаунта?", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("Выйти", role: .destructive) { auth.logout() }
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

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(logger.lines.enumerated()), id: \.offset) { item in
                        Text(item.element)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(item.offset)
                    }
                }
                .padding(12)
            }
            .onAppear { proxy.scrollTo(logger.lines.count - 1, anchor: .bottom) }
        }
        .navigationTitle("Логи")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = logger.text
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                ShareLink(item: logger.text)
                Button(role: .destructive) {
                    logger.clear()
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
    }
}
